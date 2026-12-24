package io.pdfoundry.app.data

import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNull
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageTree
import java.util.IdentityHashMap
import java.util.UUID

/** What a page may take from the page tree instead of having it itself. */
private val inherited = listOf(COSName.RESOURCES, COSName.MEDIA_BOX, COSName.CROP_BOX, COSName.ROTATE)

/** Gives a page its own entry for everything it takes from its place in the page tree, before it is moved. */
internal fun ownAttributes(page: COSDictionary) {
    for (key in inherited) if (page.getDictionaryObject(key) == null) PDPageTree.getInheritableAttribute(page, key)?.let { page.setItem(key, it) }
}

/**
 * Copies pages into a new document: all they show, their marks, their form fields and which layers are off,
 * and nothing of the other pages. Every object is copied, so the new document can be saved without the source, and a link to
 * a page that is not copied is left out.
 */
internal class PageCopier(private val source: PDDocument, pages: List<Int>, private val target: PDDocument) {
    private val wanted = pages.filter { it in 0 until source.numberOfPages }
    private val left = LeftOutPages(source, (0 until source.numberOfPages).toSet() - wanted.toSet())
    private val copies = IdentityHashMap<COSBase, COSBase>()

    fun run() {
        val originals = wanted.distinct().associateWith { source.getPage(it).cosObject }
        // First every page, still empty: links between them find the copies.
        originals.values.forEach { copies[it] = COSDictionary() }
        for (original in originals.values) fill(original, copies[original] as COSDictionary)
        form()
        val used = HashSet<Int>()
        for (index in wanted) {
            val copy = copies[originals.getValue(index)] as COSDictionary
            if (used.add(index)) target.addPage(PDPage(copy)) else {
                // The same page once more.
                val again = PDPage(COSDictionary(copy).apply { removeItem(COSName.PARENT) })
                target.addPage(again)
                copyAnnotations(target, copy, again.cosObject)
            }
        }
        PageResources.prune(target, identitySet<COSDictionary>().apply { left.content.forEach { content -> (copies[content] as? COSDictionary)?.let { add(it) } } })
        layers()
    }

    /**
     * Which of the layers on the copied pages are off: without it they would all be shown. The other layers of the
     * document stay behind with their names, and so do the headings its list of layers may have.
     */
    private fun layers() {
        val name = COSName.getPDFName("OCProperties")
        val all = source.documentCatalog.cosObject.getDictionaryObject(name) as? COSDictionary ?: return
        val used = identitySet<COSBase>()
        val waiting = ArrayDeque<COSBase>(target.pages.map { it.cosObject } + listOfNotNull(target.documentCatalog.cosObject.getDictionaryObject(COSName.ACRO_FORM)))
        while (waiting.isNotEmpty()) {
            val value = waiting.removeLast()
            if ((value !is COSDictionary && value !is COSArray) || !used.add(value)) continue
            waiting += if (value is COSDictionary) value.keySet().mapNotNull { value.getDictionaryObject(it) } else value.items().filterNotNull()
        }
        fun COSDictionary.entry(key: String) = getDictionaryObject(COSName.getPDFName(key))
        fun kept(groups: COSBase?) = COSArray().apply { groups.items().forEach { group -> copies[group]?.takeIf { it in used }?.let { add(it) } } }
        val groups = kept(all.entry("OCGs"))
        if (groups.size() == 0) return
        val shown = COSDictionary()
        (all.entry("D") as? COSDictionary)?.let { from ->
            from.entry("BaseState")?.let { shown.setItem("BaseState", it) }
            for (key in listOf("ON", "OFF", "Locked")) kept(from.entry(key)).takeIf { it.size() > 0 }?.let { shown.setItem(key, it) }
            // Layers of which only one is on at a time.
            val either = COSArray().apply { from.entry("RBGroups").items().map { kept(it) }.filter { it.size() > 0 }.forEach { add(it) } }
            if (either.size() > 0) shown.setItem("RBGroups", either)
            // Layers that change by themselves, for printing say.
            val automatic = COSArray()
            for (rule in from.entry("AS").items()) if (rule is COSDictionary) {
                val its = kept(rule.entry("OCGs"))
                if (its.size() > 0) automatic.add(COSDictionary().apply { setItem("OCGs", its); for (key in listOf("Event", "Category")) copy(rule.entry(key))?.let { setItem(key, it) } })
            }
            if (automatic.size() > 0) shown.setItem("AS", automatic)
        }
        shown.setItem("Order", kept(all.entry("OCGs")))
        target.documentCatalog.cosObject.setItem(name, COSDictionary().apply { setItem("OCGs", groups); setItem("D", shown) })
    }

    private fun fill(original: COSDictionary, copy: COSDictionary) {
        for (key in original.keySet()) if (key !in ownKeys) copy(original, key, copy)
        for (key in inherited) if (!copy.containsKey(key)) copy(PDPageTree.getInheritableAttribute(original, key))?.let { copy.setItem(key, it) }
        val marks = COSArray()
        for (mark in original.getDictionaryObject(COSName.ANNOTS).items()) {
            if (mark !is COSDictionary || left.isDeadLink(mark)) continue
            val made = copy(mark) as? COSDictionary ?: continue
            made.setItem(COSName.P, copy)
            marks.add(made)
        }
        if (marks.size() > 0) copy.setItem(COSName.ANNOTS, marks)
    }

    /** The fields of the copied pages keep their form: without it their values are not shown everywhere. */
    private fun form() {
        val form = source.documentCatalog.cosObject.getDictionaryObject(COSName.ACRO_FORM) as? COSDictionary ?: return
        val fields = COSArray()
        // Only fields with a box on a copied page were copied with it.
        for (field in form.getDictionaryObject(COSName.FIELDS).items()) copies[field ?: continue]?.let { fields.add(it) }
        if (fields.size() == 0) return
        val copy = COSDictionary()
        for (name in listOf("DR", "DA", "Q", "NeedAppearances")) copy(form, COSName.getPDFName(name), copy)
        copy.setItem(COSName.FIELDS, fields)
        target.documentCatalog.cosObject.setItem(COSName.ACRO_FORM, copy)
    }

    private fun copy(from: COSDictionary, key: COSName, to: COSDictionary) {
        if (key in dropped) return
        // A signature covers the whole file it was made in: only its picture is copied.
        if (key == COSName.V && from.getCOSName(COSName.FT) == COSName.SIG) return
        val value = from.getItem(key)
        if (key == COSName.OPT && from.getCOSName(COSName.FT) == COSName.BTN) {
            // One option for each box: those of boxes that are not copied would move the others.
            val boxes = from.getDictionaryObject(COSName.KIDS).items()
            val options = value.items()
            if (options.size == boxes.size && options.isNotEmpty()) {
                val kept = COSArray()
                options.filterIndexed { index, _ -> !left.isGone(boxes[index]) }.forEach { kept.add(copy(it) ?: COSNull.NULL) }
                to.setItem(key, kept)
                return
            }
        }
        val isAction = from.getCOSName(COSName.S)?.name == "GoTo"
        if (isAction && key.name == "SD") return
        val isDestination = (isAction && key == COSName.D) || (key == COSName.DEST && from.containsKey(COSName.SUBTYPE))
        if (isDestination && left.isGoneDestination(value)) return
        copy(if (isDestination) left.explicit(value) else value)?.let { to.setItem(key, it) }
    }

    private fun copy(value: COSBase?): COSBase? {
        val original = value.direct()
        if (original == null || original == COSNull.NULL || left.isGone(original)) return null
        copies[original]?.let { return it }
        return when (original) {
            is COSStream -> target.document.createCOSStream().also { made ->
                copies[original] = made
                made.createRawOutputStream().use { out -> original.createRawInputStream().use { it.copyTo(out) } }
                for (key in original.keySet()) if (key != COSName.LENGTH) copy(original, key, made)
            }
            is COSDictionary -> if (original.getCOSName(COSName.TYPE)?.name in documentParts) null else COSDictionary().also { made ->
                copies[original] = made
                for (key in original.keySet()) copy(original, key, made)
            }
            is COSArray -> COSArray().also { made ->
                copies[original] = made
                for (item in original.items()) {
                    if (item == null || item == COSNull.NULL) made.add(COSNull.NULL) else copy(item)?.let { made.add(it) }
                }
            }
            // A protected file is written by changing its texts, so each document needs its own.
            is COSString -> COSString(original.bytes)
            else -> original
        }
    }

    private companion object {
        /** What a copied page gets anew, or (its place in article threads) not at all. */
        val ownKeys = setOf(COSName.PARENT, COSName.ANNOTS, COSName.B)
        /** Entries that belong to the whole document's structure tree, and other apps' private data. */
        val dropped = listOf("StructParent", "StructParents", "PieceInfo").map { COSName.getPDFName(it) }.toSet()
        val documentParts = setOf("Page", "Pages", "Catalog", "StructTreeRoot", "StructElem", "Thread", "Bead")
    }
}

/**
 * Gives [copy], a new page made from [original] in the same document, marks of its own: the two pages would
 * otherwise show the same objects, and a mark moved on one would move on the other. A form field gets a
 * second box, which shows and changes the same value.
 */
internal fun copyAnnotations(document: PDDocument, original: COSDictionary, copy: COSDictionary) {
    listOf(COSName.ANNOTS, COSName.STRUCT_PARENTS, COSName.B).forEach { copy.removeItem(it) }
    val marks = original.getDictionaryObject(COSName.ANNOTS) as? COSArray ?: return
    val made = IdentityHashMap<COSDictionary, COSDictionary>()
    val list = COSArray()
    for (index in 0 until marks.size()) {
        val mark = marks.getObject(index) as? COSDictionary ?: continue
        val own = if (mark.getCOSName(COSName.SUBTYPE)?.name == "Widget") secondBox(document, marks, index, mark) else COSDictionary(mark)
        own.removeItem(COSName.STRUCT_PARENT)
        own.setItem(COSName.P, copy)
        own.getString(COSName.NM)?.let { own.setString(COSName.NM, (if (it.startsWith(Annotations.PREFIX)) Annotations.PREFIX else "") + UUID.randomUUID()) }
        made[mark] = own
        list.add(own)
    }
    // Comments, their popups and their replies belong together.
    for ((mark, own) in made) for (key in listOf("Popup", "IRT", "Parent").map { COSName.getPDFName(it) }) {
        val other = mark.getDictionaryObject(key) as? COSDictionary ?: continue
        val copied = made[other]
        if (copied != null) own.setItem(key, copied) else if (key != COSName.PARENT) own.removeItem(key)
    }
    if (list.size() > 0) copy.setItem(COSName.ANNOTS, list)
}

private val boxKeys = listOf("Type", "Subtype", "Rect", "P", "NM", "M", "F", "AP", "AS", "Border", "BS", "C", "StructParent", "OC", "H", "MK", "A").map { COSName.getPDFName(it) }

/** One more box for the form field that [box] (at [index] of its page's [marks]) shows. */
private fun secondBox(document: PDDocument, marks: COSArray, index: Int, box: COSDictionary): COSDictionary {
    if (document.documentCatalog.cosObject.getDictionaryObject(COSName.ACRO_FORM) == null) return COSDictionary(box)
    val parent = box.getDictionaryObject(COSName.PARENT) as? COSDictionary
    val field: COSDictionary
    val first: COSDictionary
    if (parent == null || box.containsKey(COSName.T)) {
        // Field and box in one object: the field keeps the object, the box becomes one of its two.
        field = box
        first = COSDictionary()
        for (key in boxKeys) box.getItem(key)?.let { first.setItem(key, it); box.removeItem(key) }
        first.setItem(COSName.PARENT, field)
        field.setItem(COSName.KIDS, COSArray().apply { add(first) })
        marks.set(index, first)
    } else {
        field = parent
        first = box
    }
    val second = COSDictionary(first)
    val kids = field.getDictionaryObject(COSName.KIDS) as? COSArray ?: return second
    val options = field.getDictionaryObject(COSName.OPT) as? COSArray
    if (field.getCOSName(COSName.FT) == COSName.BTN && options != null && options.size() == kids.size()) {
        options.add(options.get((0 until kids.size()).firstOrNull { kids.getObject(it) === first } ?: 0))
    }
    kids.add(second)
    return second
}
