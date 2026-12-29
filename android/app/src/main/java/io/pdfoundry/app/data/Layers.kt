package io.pdfoundry.app.data

import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument

/** The document's list of layers (optional content), with their names and which of them are off. */
internal object Layers {
    private val list = COSName.getPDFName("OCProperties")
    private val groups = COSName.getPDFName("OCGs")
    /** What leads from a page to the rest of the document, not to what is on it. */
    private val away = setOf(COSName.PARENT, COSName.P, COSName.B, COSName.getPDFName("StructParent"))

    private fun all(document: PDDocument) = document.documentCatalog.cosObject.getDictionaryObject(list) as? COSDictionary

    /** The layers that something on [pages] is on, or that a button there switches. */
    fun usedBy(document: PDDocument, pages: Collection<COSDictionary>): Set<COSDictionary> {
        val known = identitySet<COSBase>().apply { all(document)?.getDictionaryObject(groups).items().forEach { if (it != null) add(it) } }
        val used = identitySet<COSDictionary>()
        if (known.isEmpty()) return used
        val seen = identitySet<COSBase>()
        val waiting = ArrayDeque<COSBase>()
        for (page in pages) {
            seen += page
            page.keySet().filter { it !in away }.mapNotNullTo(waiting) { page.getDictionaryObject(it) }
            PageResources.of(page)?.let { waiting += it }
        }
        while (waiting.isNotEmpty()) {
            val value = waiting.removeLast()
            if ((value !is COSDictionary && value !is COSArray) || !seen.add(value)) continue
            when {
                value is COSArray -> waiting += value.items().filterNotNull()
                value in known -> used += value as COSDictionary
                // A link leads to another page.
                value is COSDictionary && value.getCOSName(COSName.TYPE) != COSName.PAGE -> value.keySet().filter { it !in away }.mapNotNullTo(waiting) { value.getDictionaryObject(it) }
            }
        }
        return used
    }

    /** Takes [layers] out of the list, wherever it names them; the whole list when none are left. */
    fun remove(document: PDDocument, layers: Set<COSDictionary>) {
        val all = all(document) ?: return
        if (layers.isEmpty()) return
        clean(all, layers, identitySet())
        if (all.getDictionaryObject(groups).items().isEmpty()) document.documentCatalog.cosObject.removeItem(list)
    }

    /** True when [value] named one of [layers] and has no others: a heading over nothing, a rule for nothing. */
    private fun clean(value: COSBase, layers: Set<COSDictionary>, seen: MutableSet<COSBase>): Boolean {
        if (!seen.add(value)) return false
        var changed = false
        when (value) {
            is COSArray -> {
                for (i in value.size() - 1 downTo 0) {
                    val item = value.getObject(i) ?: continue
                    if (item in layers || clean(item, layers, seen)) {
                        value.remove(i)
                        changed = true
                    }
                }
                return changed && value.items().none { it is COSDictionary || it is COSArray }
            }
            is COSDictionary -> {
                if (value.getCOSName(COSName.TYPE) == COSName.OCG) return false
                for (key in value.keySet().toList()) if (clean(value.getDictionaryObject(key) ?: continue, layers, seen) && key == groups) changed = true
                return changed
            }
            else -> return false
        }
    }
}
