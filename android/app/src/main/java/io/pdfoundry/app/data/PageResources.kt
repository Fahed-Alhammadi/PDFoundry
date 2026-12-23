package io.pdfoundry.app.data

import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPageTree
import java.util.IdentityHashMap

/**
 * A page's resources (fonts, pictures, drawings). Many PDFs have one list that all pages share, so it can
 * hold the pictures and texts of pages that are no longer in the file.
 */
internal object PageResources {
    /** What can carry a page's content. Fonts and colours stay as they are. */
    private val content = listOf(COSName.XOBJECT, COSName.PATTERN, COSName.PROPERTIES)

    /** The resources of [page], its own or those it takes from the page tree. */
    fun of(page: COSDictionary): COSDictionary? = PDPageTree.getInheritableAttribute(page, COSName.RESOURCES).direct() as? COSDictionary

    /** Everything in the lists that [pages] can reach: what may hold their content. */
    fun contentOf(pages: Collection<COSDictionary>): Set<COSDictionary> {
        val found = identitySet<COSDictionary>()
        for (list in Reach(pages).lists) content.forEach { found += list.entries(it) }
        return found
    }

    /** Takes [others] (the content of pages that are gone) out of every list in [document], except what a page still draws. */
    fun prune(document: PDDocument, others: Set<COSDictionary>) {
        if (others.isEmpty()) return
        val reached = Reach(document.pages.map { it.cosObject }).lists
        val lists = (reached + treeLists(document)).filter { list -> content.any { key -> list.entries(key).any { it in others } } }
        if (lists.isEmpty()) return
        // Reading what every page draws takes time: only when a page can still reach one of the lists.
        val use = Use()
        if (lists.any { it in reached }) for (page in document.pages) use.page(page.cosObject, page.contents)
        for (list in lists) {
            val names = use.names[list]
            if (names != null && names.all) continue
            for (key in content) {
                val entries = list.getDictionaryObject(key) as? COSDictionary ?: continue
                val kept = COSDictionary()
                entries.entrySet().filter { it.key.name in names?.used.orEmpty() || (it.value.direct() as? COSDictionary) !in others }.forEach { kept.setItem(it.key, it.value) }
                if (kept.keySet().isEmpty()) list.removeItem(key) else list.setItem(key, kept)
            }
        }
    }

    /** The lists on the page tree itself, which stay in the file even when no page takes them. */
    private fun treeLists(document: PDDocument): Set<COSDictionary> {
        val found = identitySet<COSDictionary>()
        val seen = identitySet<COSDictionary>()
        fun walk(node: COSDictionary) {
            if (!node.containsKey(COSName.KIDS) || !seen.add(node)) return
            (node.getDictionaryObject(COSName.RESOURCES) as? COSDictionary)?.let { found += it }
            node.getDictionaryObject(COSName.KIDS).items().forEach { (it as? COSDictionary)?.let(::walk) }
        }
        walk(document.pages.cosObject)
        return found
    }

    private fun COSDictionary.entries(key: COSName): List<COSDictionary> =
        (getDictionaryObject(key) as? COSDictionary)?.let { all -> all.keySet().mapNotNull { all.getDictionaryObject(it) as? COSDictionary } }.orEmpty()

    /** The appearance streams of a page's marks and fields. */
    private fun appearances(page: COSDictionary): List<COSStream> = page.getDictionaryObject(COSName.ANNOTS).items().filterIsInstance<COSDictionary>()
        .mapNotNull { it.getDictionaryObject(COSName.AP) as? COSDictionary }
        .flatMap { ap -> ap.keySet().mapNotNull { ap.getDictionaryObject(it) as? COSDictionary } }
        .flatMap { state -> if (state is COSStream) listOf(state) else state.keySet().mapNotNull { state.getDictionaryObject(it) as? COSStream } }

    private fun isType3(font: COSDictionary) = font.getCOSName(COSName.SUBTYPE)?.name == "Type3"
    private fun softMask(state: COSDictionary) = (state.getDictionaryObject(COSName.SMASK) as? COSDictionary)?.getDictionaryObject(COSName.G) as? COSStream

    /** Every list of resources the pages can reach. */
    private class Reach(pages: Collection<COSDictionary>) {
        val lists = identitySet<COSDictionary>()

        init {
            val waiting = ArrayDeque<COSDictionary>()
            fun add(holder: COSDictionary?) {
                (holder?.getDictionaryObject(COSName.RESOURCES) as? COSDictionary)?.let { waiting += it }
            }
            for (page in pages) {
                of(page)?.let { waiting += it }
                appearances(page).forEach { add(it) }
            }
            while (waiting.isNotEmpty()) {
                val list = waiting.removeLast()
                if (!lists.add(list)) continue
                (list.entries(COSName.XOBJECT) + list.entries(COSName.PATTERN)).forEach { add(it) }
                list.entries(COSName.FONT).filter { isType3(it) }.forEach { add(it) }
                list.entries(COSName.EXT_G_STATE).forEach { add(softMask(it)) }
            }
        }
    }

    private class Names {
        val used = HashSet<String>()
        /** Something that uses the list could not be read: all of it stays. */
        var all = false
    }

    /** Which names of each list are used, found by reading what the pages draw. */
    private class Use {
        val names = IdentityHashMap<COSDictionary, Names>()
        private val read = IdentityHashMap<COSStream, MutableSet<COSDictionary>>()

        fun page(page: COSDictionary, contents: java.io.InputStream?) {
            val list = of(page) ?: return
            scan(list) { contents?.use { it.readBytes() } ?: ByteArray(0) }
            appearances(page).forEach { stream(it, list) }
        }

        private fun stream(stream: COSStream, holder: COSDictionary) {
            val list = stream.getDictionaryObject(COSName.RESOURCES) as? COSDictionary ?: holder
            if (read.getOrPut(stream) { identitySet() }.add(list)) scan(list) { stream.createInputStream().use { it.readBytes() } }
        }

        private fun scan(list: COSDictionary, bytes: () -> ByteArray) {
            val known = names.getOrPut(list) { Names() }
            val here = try {
                namesIn(bytes())
            } catch (e: Exception) {
                known.all = true
                return
            }
            known.used += here
            fun named(key: COSName) = (list.getDictionaryObject(key) as? COSDictionary)?.let { all -> all.keySet().filter { it.name in here }.mapNotNull { all.getDictionaryObject(it) as? COSDictionary } }.orEmpty()
            named(COSName.XOBJECT).filter { it.getCOSName(COSName.SUBTYPE) != COSName.IMAGE }.forEach { if (it is COSStream) stream(it, list) }
            named(COSName.PATTERN).forEach { if (it is COSStream) stream(it, list) }
            named(COSName.EXT_G_STATE).forEach { state -> softMask(state)?.let { stream(it, list) } }
            named(COSName.FONT).filter { isType3(it) }.forEach { font ->
                val own = font.getDictionaryObject(COSName.RESOURCES) as? COSDictionary ?: list
                font.entries(COSName.CHAR_PROCS).forEach { if (it is COSStream) stream(it, own) }
            }
        }
    }

    /** Every /Name written in a content stream. One inside a text or a picture counts too: that only keeps more. */
    internal fun namesIn(bytes: ByteArray): Set<String> {
        val found = HashSet<String>()
        var i = 0
        while (i < bytes.size) {
            if (bytes[i++] != '/'.code.toByte()) continue
            val name = java.io.ByteArrayOutputStream()
            while (i < bytes.size) {
                val c = bytes[i].toInt() and 0xFF
                if (c <= 32 || c.toChar() in "()<>[]{}/%") break
                val hex = if (c == '#'.code && i + 2 < bytes.size) String(bytes, i + 1, 2, Charsets.ISO_8859_1).toIntOrNull(16) else null
                name.write(hex ?: c)
                i += if (hex != null) 3 else 1
            }
            // PdfBox reads a name as UTF-8 when it can, else as Windows-1252.
            found += String(name.toByteArray(), Charsets.UTF_8)
            found += String(name.toByteArray(), java.nio.charset.Charset.forName("windows-1252"))
        }
        return found
    }
}
