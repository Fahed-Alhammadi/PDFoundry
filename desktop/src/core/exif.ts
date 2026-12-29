// The orientation a JPEG's EXIF data asks for: phones save photos as the sensor sees them and note which way is up.
// PDF viewers ignore the note, so PDFoundry applies it where a photo becomes a page, and removes it where a picture
// from a PDF is decoded by the window (which would turn it).

/** Where the orientation value stands in the file, and how it is read. Null when there is none. */
function find(bytes: Uint8Array): { at: number; little: boolean } | null {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  try {
    if (view.getUint16(0) !== 0xffd8) return null;
    for (let at = 2; ; at += 2 + view.getUint16(at + 2)) {
      const marker = view.getUint16(at);
      if (marker >> 8 !== 0xff || marker === 0xffda) return null; // the picture itself starts, or this is no segment
      if (marker !== 0xffe1 || view.getUint32(at + 4) !== 0x45786966) continue; // "Exif"
      const end = Math.min(at + 2 + view.getUint16(at + 2), bytes.length); // of the segment
      const tiff = at + 10;
      const little = view.getUint16(tiff) === 0x4949;
      const directory = tiff + view.getUint32(tiff + 4, little);
      for (let i = 0; i < view.getUint16(directory, little); i++) {
        const entry = directory + 2 + i * 12;
        if (entry + 12 > end) return null;
        if (view.getUint16(entry, little) === 0x0112) return { at: entry + 8, little };
      }
      return null;
    }
  } catch {
    return null; // cut short
  }
}

/** 1 (upright) to 8, as EXIF counts them. 1 also when the file does not say. */
export function jpegOrientation(bytes: Uint8Array): number {
  const found = find(bytes);
  const value = found ? new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength).getUint16(found.at, found.little) : 1;
  return value >= 1 && value <= 8 ? value : 1;
}

/** The same JPEG marked as upright, so nothing turns it when it is decoded. The bytes given are not changed. */
export function withoutOrientation(bytes: Uint8Array): Uint8Array {
  if (jpegOrientation(bytes) === 1) return bytes;
  const out = bytes.slice();
  const { at, little } = find(out)!;
  new DataView(out.buffer, out.byteOffset, out.byteLength).setUint16(at, 1, little);
  return out;
}
