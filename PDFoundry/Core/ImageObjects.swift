import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The image objects of a PDF file, found in its bytes, and how to write new versions of them.
///
/// The file is read through byte offsets into the one `Data` (no text copies of it), so memory stays close to one
/// copy of the file plus the one picture being re-encoded. Only pictures that can be re-encoded exactly are taken:
/// 8 bits per component, DeviceGray, DeviceRGB or ICCBased with 1 or 3 components, Flate (with or without a PNG
/// predictor) or JPEG, and no /Decode, /ImageMask, /Mask or /OC (a layer). Everything else (Indexed, Separation, DeviceN,
/// Lab, CMYK…) is left exactly as it is. The new version keeps the colour space as it was written, with its profile. A
/// picture with a soft mask keeps it untouched (the mask object is not changed).
nonisolated struct ImageObjects {
    let number: Int
    let generation: Int
    let width: Int
    let height: Int
    let filter: String
    let predictor: Int
    /// 1 (gray) or 3 (RGB), from the colour space.
    let components: Int
    /// The colour space as the file says it: a name, an array or a reference.
    let colorSpace: String
    let smask: String?
    private let file: Data
    private let range: Range<Int>

    /// The stream's bytes (shares the file's storage).
    var stream: Data { file[range] }

    // MARK: Finding

    /// One object of the file: where its body starts and its "endobj" begins, and, when it has one, where its "stream"
    /// keyword is and the stream's bytes as told by "endstream".
    struct Object {
        let number: Int
        let generation: Int
        let body: Range<Int>
        var stream: (keyword: Int, bytes: Range<Int>)?
    }

    /// The widths and heights taken as real. A damaged file can claim any number; a picture that claims more is left
    /// as it is.
    private static let sides = 1...100_000

    static func find(in data: Data) -> [ImageObjects] {
        let objects = latestObjects(in: data)
        var masks: Set<Int> = []
        var candidates: [ImageObjects] = []
        for object in objects.values {
            guard let stream = object.stream else { continue }
            let dictionary = text(data, object.body.lowerBound..<stream.keyword)
            if let mask = match(#"/SMask\s+(\d+)\s+\d+\s+R"#, in: dictionary).flatMap(Int.init) { masks.insert(mask) }
            guard match(#"/Subtype\s*/(Image)\b"#, in: dictionary) != nil,
                  match(#"/(ImageMask)\s+true"#, in: dictionary) == nil,
                  match(#"/(Mask)\b"#, in: dictionary) == nil,
                  match(#"/(Decode)\b"#, in: dictionary) == nil,
                  match(#"/(SMaskInData)\b"#, in: dictionary) == nil,
                  match(#"/(OC)\b"#, in: dictionary) == nil,
                  match(#"/BitsPerComponent\s+(\d+)"#, in: dictionary) == "8",
                  let width = match(#"/Width\s+(\d+)"#, in: dictionary).flatMap(Int.init), sides.contains(width),
                  let height = match(#"/Height\s+(\d+)"#, in: dictionary).flatMap(Int.init), sides.contains(height),
                  let filter = match(#"/Filter\s*\[?\s*/(\w+)\s*\]?"#, in: dictionary),
                  filter == "FlateDecode" || filter == "DCTDecode",
                  match(#"/Filter\s*\[\s*/\w+\s+/(\w+)"#, in: dictionary) == nil, // one filter only
                  let color = colorSpace(dictionary, objects: objects, data: data),
                  let predictor = predictor(dictionary, objects: objects, data: data),
                  !stream.bytes.isEmpty else { continue }
            candidates.append(ImageObjects(
                number: object.number, generation: object.generation, width: width, height: height, filter: filter,
                predictor: predictor,
                components: color.components, colorSpace: color.entry,
                smask: match(#"/SMask\s+(\d+\s+\d+\s+R)"#, in: dictionary),
                file: data, range: stream.bytes))
        }
        return candidates.filter { !masks.contains($0.number) }.sorted { $0.number < $1.number }
    }

    /// Every object of the file, keeping only the last version of each object number (an incremental update's
    /// newer version wins, as it does for any reader). What looks like an object inside a stream (an attached PDF, stored as
    /// it is) is not one of this file.
    static func latestObjects(in data: Data) -> [Int: Object] {
        var headers: [(number: Int, generation: Int, start: Int)] = []
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            let bytes = buffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
            var index = 0
            while index + 3 <= count {
                defer { index += 1 }
                guard bytes[index] == 0x6F, bytes[index + 1] == 0x62, bytes[index + 2] == 0x6A else { continue } // "obj"
                if index + 3 < count, !(isSpace(bytes[index + 3]) || bytes[index + 3] == 0x3C || bytes[index + 3] == 0x5B
                                        || bytes[index + 3] == 0x2F || bytes[index + 3] == 0x28) { continue }
                // Back over: spaces, generation, spaces, number.
                var cursor = index - 1
                guard cursor >= 0, isSpace(bytes[cursor]) else { continue }
                while cursor >= 0, isSpace(bytes[cursor]) { cursor -= 1 }
                var generation = 0, scale = 1, digits = 0
                // Counted only as far as a real file goes: a damaged one can have digits without end.
                while cursor >= 0, digits < 6, isDigit(bytes[cursor]) {
                    generation += Int(bytes[cursor] - 0x30) * scale; scale *= 10; cursor -= 1; digits += 1
                }
                guard digits > 0, digits < 6, cursor >= 0, isSpace(bytes[cursor]) else { continue }
                while cursor >= 0, isSpace(bytes[cursor]) { cursor -= 1 }
                var number = 0
                scale = 1; digits = 0
                while cursor >= 0, digits < 11, isDigit(bytes[cursor]) {
                    number += Int(bytes[cursor] - 0x30) * scale; scale *= 10; cursor -= 1; digits += 1
                }
                guard digits > 0, digits < 11, cursor < 0 || isSpace(bytes[cursor]) || bytes[cursor] == 0x3E else { continue }
                headers.append((number, generation, index + 3))
            }
        }
        let endobj = Data("endobj".utf8)
        let starts = Dictionary(grouping: headers, by: \.number).mapValues { $0.map(\.start) }
        var objects: [Int: Object] = [:]
        /// The end of the last object with a stream.
        var passed = 0
        /// Set once there is no "endstream" any more, so a damaged file isn't searched to its end again and again.
        var hasMoreStreams = true
        for (position, header) in headers.enumerated() where header.start >= passed {
            var next = position + 1
            // An object ends at its "endobj" (searched only up to the next object's header).
            var limit = next < headers.count ? headers[next].start : data.count
            var from = header.start
            var stream: (keyword: Int, bytes: Range<Int>)?
            if hasMoreStreams, let (keyword, start) = streamStart(in: header.start..<limit, of: data) {
                let dictionary = text(data, header.start..<keyword)
                guard let end = streamEnd(from: start, dictionary: dictionary, starts: starts, in: data) else {
                    hasMoreStreams = false
                    continue
                }
                stream = (keyword, start..<end.bytes)
                from = end.keyword + 9
                while next < headers.count, headers[next].start < from { next += 1 }
                limit = next < headers.count ? headers[next].start : data.count
                passed = from
            }
            guard let end = data.range(of: endobj, in: from..<limit)?.lowerBound else { continue }
            objects[header.number] = Object(number: header.number, generation: header.generation, body: header.start..<end, stream: stream)
        }
        return objects
    }

    /// The "stream" keyword after an object's dictionary, and where the bytes after it start. `range` ends before the next
    /// object at the latest.
    private static func streamStart(in range: Range<Int>, of data: Data) -> (keyword: Int, bytes: Int)? {
        // A stream's "endobj" comes after its bytes; one before the word means that the word is in another place.
        let end = data.range(of: Data("endobj".utf8), in: range)?.lowerBound ?? range.upperBound
        var from = range.lowerBound
        while let found = data.range(of: Data("stream".utf8), in: from..<end) {
            from = found.upperBound
            // After ">>" and before an end of line; the same word in a text or in "endstream" is not it.
            var before = found.lowerBound - 1
            while before > range.lowerBound, isSpace(data[before]) { before -= 1 }
            guard before > range.lowerBound, data[before] == 0x3E, data[before - 1] == 0x3E,
                  found.upperBound < data.count, isSpace(data[found.upperBound]) else { continue }
            var start = found.upperBound
            if data[start] == 0x0D { start += 1 }
            if start < data.count, data[start] == 0x0A { start += 1 }
            return (found.lowerBound, start)
        }
        return nil
    }

    /// Where the stream's bytes end, and the "endstream" after them. The stream may hold that word itself, so the one that
    /// /Length leads to is taken; when /Length can't be used, the first.
    private static func streamEnd(from start: Int, dictionary: String, starts: [Int: [Int]], in data: Data) -> (bytes: Int, keyword: Int)? {
        let word = Data("endstream".utf8)
        var lengths: [Int] = []
        if let indirect = match(#"/Length\s+(\d+)\s+\d+\s+R"#, in: dictionary).flatMap(Int.init) {
            // The object may be anywhere, and there may be others with its number inside streams: only a length that leads to
            // "endstream" is believed.
            lengths = (starts[indirect] ?? []).compactMap { match(#"^\s*(\d+)"#, in: text(data, $0..<data.count, limit: 32)).flatMap(Int.init) }
        } else if let direct = match(#"/Length\s+(\d+)"#, in: dictionary).flatMap(Int.init) {
            lengths = [direct]
        }
        for length in lengths where length <= data.count - start {
            var end = start + length
            for _ in 0..<2 where end < data.count && (data[end] == 0x0D || data[end] == 0x0A) { end += 1 }
            if data[end...].starts(with: word) { return (start + length, end) }
        }
        guard let keyword = data.range(of: word, in: start..<data.count)?.lowerBound else { return nil }
        var end = keyword
        if end > start, data[end - 1] == 0x0A { end -= 1 }
        if end > start, data[end - 1] == 0x0D { end -= 1 }
        return (end, keyword)
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 || b == 0x0C || b == 0x00 }

    /// The predictor from /DecodeParms (or /DP), 1 when there is none. The parameters, or the predictor itself, may be a
    /// reference to another object. Nil when that can't be followed (it may be in a compressed object stream): without the
    /// predictor the stored differences would be taken for pixels, so such a picture is left as it is.
    private static func predictor(_ dictionary: String, objects: [Int: Object], data: Data) -> Int? {
        guard let start = dictionary.range(of: #"/(DecodeParms|DP)\b"#, options: .regularExpression) else { return 1 }
        var parameters = String(dictionary[start.upperBound...])
        // A reference may lead to another one; a broken file could go round in circles.
        for _ in 0..<4 {
            guard let reference = match(#"^\s*\[?\s*(\d+)\s+\d+\s+R\b"#, in: parameters).flatMap(Int.init) else {
                guard let value = match(#"/Predictor\s+(\d+(?:\s+\d+\s+R\b)?)"#, in: parameters) else { return 1 }
                if let direct = Int(value) { return direct }
                guard let number = value.split(separator: " ").first.flatMap({ Int($0) }), let object = objects[number] else { return nil }
                return Int(text(data, object.body, limit: 64).trimmingCharacters(in: .whitespacesAndNewlines))
            }
            guard let object = objects[reference] else { return nil }
            parameters = text(data, object.body, limit: 4096)
        }
        return nil
    }

    /// The image's colour space as written, with 1 or 3 components, when it is gray or RGB (DeviceGray, DeviceRGB, ICCBased
    /// with N 1 or 3), else nil.
    private static func colorSpace(_ dictionary: String, objects: [Int: Object], data: Data) -> (entry: String, components: Int)? {
        func components(of space: String, depth: Int) -> Int? {
            let trimmed = space.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("/DeviceGray") { return 1 }
            if trimmed.hasPrefix("/DeviceRGB") { return 3 }
            if let icc = match(#"^\[\s*/ICCBased\s+(\d+)\s+\d+\s+R\s*\]"#, in: trimmed).flatMap(Int.init), let object = objects[icc] {
                let n = match(#"/N\s+(\d+)"#, in: text(data, object.body, limit: 2048)).flatMap(Int.init)
                return n == 1 || n == 3 ? n : nil
            }
            if depth < 2, let reference = match(#"^(\d+)\s+\d+\s+R"#, in: trimmed).flatMap(Int.init), let object = objects[reference] {
                return components(of: text(data, object.body, limit: 512), depth: depth + 1)
            }
            return nil
        }
        guard let start = dictionary.range(of: "/ColorSpace") else { return nil }
        let written = String(dictionary[start.upperBound...].prefix(200))
        guard let components = components(of: written, depth: 0),
              let entry = match(#"^\s*(/\w+|\[[^\[\]]*\]|\d+\s+\d+\s+R\b)"#, in: written) else { return nil }
        return (entry, components)
    }

    private static func text(_ data: Data, _ range: Range<Int>, limit: Int = 16_384) -> String {
        let end = min(range.upperBound, range.lowerBound + limit)
        guard end > range.lowerBound else { return "" }
        return String(decoding: data[range.lowerBound..<end], as: UTF8.self)
    }

    private static func match(_ pattern: String, in text: String) -> String? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let found = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(found.range(at: 1), in: text) else { return nil }
        return String(text[range]).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    // MARK: Decoding

    /// The picture, decoded, or nil when it doesn't decode to exactly /Width × /Height with its colour space.
    func image() -> CGImage? {
        if filter == "DCTDecode" {
            guard let source = CGImageSourceCreateWithData(stream as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width == width, image.height == height,
                  let model = image.colorSpace?.model,
                  (components == 3 && model == .rgb) || (components == 1 && model == .monochrome) else { return nil }
            // The PDF's colour space says what the numbers mean, not a profile inside the JPEG: they must not be converted.
            return image.copy(colorSpace: components == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB())
        }
        guard stream.count > 2, let inflated = try? (stream.dropFirst(2) as NSData).decompressed(using: .zlib) as Data else { return nil }
        let rowLength = width * components
        var raw = inflated
        if predictor >= 10 {
            guard inflated.count == height * (rowLength + 1),
                  let unfiltered = Self.unpredict(inflated, width: width, height: height, components: components) else { return nil }
            raw = unfiltered
        } else if predictor != 1 {
            return nil
        }
        guard raw.count == rowLength * height, let provider = CGDataProvider(data: raw as CFData) else { return nil }
        let space = components == 1 ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * components,
                       bytesPerRow: rowLength, space: space, bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Undoes PNG row filters (predictors 10–15).
    static func unpredict(_ data: Data, width: Int, height: Int, components: Int) -> Data? {
        let rowLength = width * components
        guard data.count >= (rowLength + 1) * height else { return nil }
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: rowLength * height)
        for row in 0..<height {
            let type = input[row * (rowLength + 1)]
            let source = row * (rowLength + 1) + 1
            let target = row * rowLength
            for column in 0..<rowLength {
                let x = Int(input[source + column])
                let left = column >= components ? Int(output[target + column - components]) : 0
                let up = row > 0 ? Int(output[target - rowLength + column]) : 0
                let upLeft = row > 0 && column >= components ? Int(output[target - rowLength + column - components]) : 0
                let value: Int
                switch type {
                case 0: value = x
                case 1: value = x + left
                case 2: value = x + up
                case 3: value = x + (left + up) / 2
                case 4:
                    let p = left + up - upLeft
                    let pa = abs(p - left), pb = abs(p - up), pc = abs(p - upLeft)
                    value = x + (pa <= pb && pa <= pc ? left : (pb <= pc ? up : upLeft))
                default: return nil
                }
                output[target + column] = UInt8(value & 0xFF)
            }
        }
        return Data(output)
    }

    // MARK: Writing

    /// A new version of this object, as a JPEG no larger than `maximumSide` pixels, or nil if it can't be decoded
    /// exactly or the JPEG isn't clearly smaller.
    func recompressed(maximumSide: CGFloat, quality: CGFloat) -> (number: Int, generation: Int, body: Data)? {
        guard let image = image() else { return nil }
        let scale = min(1, maximumSide / CGFloat(max(image.width, image.height)))
        guard let target = scale < 1 ? Self.scaled(image, by: scale, gray: components == 1) : image else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, target, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), Double(output.length) < Double(stream.count) * 0.9 else { return nil }
        var dictionary = "<< /Type /XObject /Subtype /Image /Width \(target.width) /Height \(target.height) "
        dictionary += "/ColorSpace \(colorSpace) /BitsPerComponent 8 /Filter /DCTDecode "
        if let smask { dictionary += "/SMask \(smask) " }
        dictionary += "/Length \(output.length) >>"
        var body = Data("\(number) \(generation) obj\n\(dictionary)\nstream\n".utf8)
        body.append(output as Data)
        body.append(Data("\nendstream\nendobj\n".utf8))
        return (number, generation, body)
    }

    private static func scaled(_ image: CGImage, by scale: CGFloat, gray: Bool) -> CGImage? {
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `data` with new versions of some objects appended as an incremental update (a new cross-reference section
    /// pointing at them). PDFKit reads the update and then writes a clean file without the old versions.
    static func update(_ data: Data, replacing objects: [(number: Int, generation: Int, body: Data)]) -> Data? {
        // The last trailer: found from the last "startxref", either a classic table's trailer or an xref stream.
        let tailStart = max(0, data.count - 2048)
        guard let startxref = data.range(of: Data("startxref".utf8), options: .backwards, in: tailStart..<data.count),
              let previous = match(#"^\s*(\d+)"#, in: text(data, startxref.upperBound..<data.count, limit: 64)).flatMap(Int.init),
              previous < data.count else { return nil }
        let trailerText: String
        if text(data, previous..<data.count, limit: 4).hasPrefix("xref"),
           let trailer = data.range(of: Data("trailer".utf8), in: previous..<data.count) {
            trailerText = text(data, trailer.upperBound..<data.count, limit: 4096)
        } else {
            trailerText = text(data, previous..<data.count, limit: 4096)
        }
        guard let root = match(#"/Root\s+(\d+\s+\d+\s+R)"#, in: trailerText) else { return nil }
        let info = match(#"/Info\s+(\d+\s+\d+\s+R)"#, in: trailerText)
        let highest = latestObjects(in: data).keys.max() ?? 0
        let size = max(highest + 1, match(#"/Size\s+(\d+)"#, in: trailerText).flatMap(Int.init) ?? 0)

        var result = data
        result.append(Data("\n".utf8))
        var offsets: [(Int, Int, Int)] = []
        for object in objects.sorted(by: { $0.number < $1.number }) {
            offsets.append((object.number, object.generation, result.count))
            result.append(object.body)
        }
        let xref = result.count
        var table = "xref\n"
        for (number, generation, offset) in offsets {
            table += "\(number) 1\n" + String(format: "%010d %05d n \n", offset, generation)
        }
        table += "trailer\n<< /Size \(size) /Root \(root) \(info.map { "/Info \($0) " } ?? "")/Prev \(previous) >>\nstartxref\n\(xref)\n%%EOF\n"
        result.append(Data(table.utf8))
        return result
    }
}
