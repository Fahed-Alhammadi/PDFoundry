package io.pdfoundry.app.data

import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNull
import com.tom_roush.pdfbox.cos.COSNumber
import com.tom_roush.pdfbox.cos.COSObject
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.util.Collections
import java.util.IdentityHashMap

internal fun <T> identitySet(): MutableSet<T> = Collections.newSetFromMap(IdentityHashMap())

/** The object itself, not a reference to it. */
internal fun COSBase?.direct(): COSBase? = if (this is COSObject) `object` else this

/** What an array holds, without references; empty for anything else. */
internal fun COSBase?.items(): List<COSBase?> = (direct() as? COSArray)?.let { array -> (0 until array.size()).map { array.getObject(it) } }.orEmpty()

private val StructDestination = COSName.getPDFName("SD")

/**
 * The pages of a document that are leaving it (deleted, or not among those extracted), and everything that
 * belongs to them: their marks, form fields and named destinations. A file is written with whatever can
 * still be reached from it, so one forgotten link to a page would keep all of that page in the file.
 */
internal class LeftOutPages(private val document: PDDocument, leaving: Set<Int>) {
    private val catalog = document.documentCatalog.cosObject
    private val staying = identitySet<COSDictionary>()
    private val leavingPages = identitySet<COSDictionary>()
    /** Everything that goes with the pages, besides the pages. */
    private val gone = identitySet<COSDictionary>()
    private val goneElements = identitySet<COSDictionary>()
    /** Named destinations: what each name stands for. */
    private val named = HashMap<String, COSBase>()
    private var fieldsGone = false
    private var structureDropped = false
    /** Marks shown on a page that stays. */
    private val live = identitySet<COSDictionary>()

    /** The pictures and drawings of the leaving pages, which may also be in the resources of others. */
    val content: Set<COSDictionary>

    init {
        document.pages.forEachIndexed { index, page -> (if (index in leaving) leavingPages else staying) += page.cosObject }
        leavingPages -= staying
        staying.forEach { page -> live += page.annotations() }
        leavingPages.forEach { page -> gone += page.annotations().filter { it !in live } }
        content = PageResources.contentOf(leavingPages)
        val seen = identitySet<COSDictionary>()
        (catalog.getDictionaryObject(COSName.ACRO_FORM) as? COSDictionary)?.getDictionaryObject(COSName.FIELDS).items().forEach { (it as? COSDictionary)?.let { field -> field(field, seen) } }
        collectNames()
    }

    private fun COSDictionary.annotations(): List<COSDictionary> = getDictionaryObject(COSName.ANNOTS).items().filterIsInstance<COSDictionary>()

    /** A field goes when it had boxes on the leaving pages and has none anywhere else. True when it goes. */
    private fun field(field: COSDictionary, seen: MutableSet<COSDictionary>): Boolean {
        if (!seen.add(field)) return field in gone
        val kids = field.getDictionaryObject(COSName.KIDS).items().filterIsInstance<COSDictionary>()
        if (kids.isEmpty()) {
            // A box its page does not list, only pointing there itself.
            if (field !in live && (field.getDictionaryObject(COSName.P) as? COSDictionary)?.let(::isGonePage) == true) gone += field
        } else if (kids.map { field(it, seen) }.all { it }) gone += field
        if (field in gone) fieldsGone = true
        return field in gone
    }

    // Links -----------------------------------------------------------------------------------------

    private fun key(value: COSBase?): String? = when (value) {
        is COSName -> value.name
        is COSString -> value.string
        else -> null
    }

    private fun collectNames() {
        (catalog.getDictionaryObject(COSName.DESTS) as? COSDictionary)?.let { old -> old.keySet().forEach { name -> old.getDictionaryObject(name)?.let { named[name.name] = it } } }
        val seen = identitySet<COSDictionary>()
        fun walk(node: COSDictionary?) {
            if (node == null || !seen.add(node)) return
            val pairs = node.getDictionaryObject(COSName.NAMES).items()
            for (i in 0 until pairs.size - 1 step 2) key(pairs[i])?.let { name -> pairs[i + 1]?.let { named[name] = it } }
            node.getDictionaryObject(COSName.KIDS).items().forEach { walk(it as? COSDictionary) }
        }
        walk((catalog.getDictionaryObject(COSName.NAMES) as? COSDictionary)?.getDictionaryObject(COSName.DESTS) as? COSDictionary)
    }

    /** A destination without its name: the array that starts with the page. */
    fun explicit(destination: COSBase?): COSBase? {
        val value = destination.direct()
        val found = key(value)?.let { named[it].direct() } ?: value
        return if (found is COSDictionary) found.getDictionaryObject(COSName.D) else found
    }

    /** The page a bookmark leads to, by itself, by name or by an action; null when it is none of this document. */
    fun pageOf(bookmark: COSDictionary): COSDictionary? {
        val action = (bookmark.getDictionaryObject(COSName.A) as? COSDictionary)?.takeIf { it.getCOSName(COSName.S)?.name == "GoTo" }
        return listOf(bookmark.getItem(COSName.DEST), action?.getItem(COSName.D), action?.getItem(StructDestination)).firstNotNullOfOrNull { destination ->
            when (val first = (explicit(destination) as? COSArray)?.takeIf { it.size() > 0 }?.getObject(0)) {
                // Some programs write the page's number.
                is COSNumber -> first.intValue().takeIf { it in 0 until document.numberOfPages }?.let { document.getPage(it).cosObject }
                // A part of the structure tree says which page it is on.
                is COSDictionary -> if (first in staying || first in leavingPages) first else first.getDictionaryObject(COSName.PG) as? COSDictionary
                else -> null
            }
        }
    }

    fun isGoneDestination(destination: COSBase?): Boolean = isGone(explicit(destination))

    /** True for what leaves with the pages, and for a destination or an action that leads to it. */
    fun isGone(value: COSBase?): Boolean = when (val it = value.direct()) {
        is COSDictionary -> it in gone || it in goneElements || isGonePage(it) || (it.getCOSName(COSName.S)?.name == "GoTo" && (isGoneDestination(it.getItem(COSName.D)) || isGone(it.getItem(StructDestination))))
        is COSArray -> it.size() > 0 && (it.getObject(0) as? COSDictionary)?.let { first -> isGonePage(first) || first in goneElements } == true
        else -> false
    }

    /** Also a page an older version deleted, which a bookmark still kept in the file. */
    private fun isGonePage(value: COSDictionary) = value in leavingPages || (value.getCOSName(COSName.TYPE) == COSName.PAGE && value !in staying)

    /** A link that would have nowhere to go. */
    fun isDeadLink(annotation: COSDictionary): Boolean =
        annotation.getCOSName(COSName.SUBTYPE)?.name == "Link" && (isGoneDestination(annotation.getItem(COSName.DEST)) || isGone(annotation.getItem(COSName.A)))

    // Taking the pages out of their own document ------------------------------------------------------

    /** Removes the pages from the document, with everything in it that belongs or leads to them. */
    fun remove() {
        (catalog.getDictionaryObject(COSName.OUTLINES) as? COSDictionary)?.let { outline(it, identitySet(), 0) }
        structure()
        form()
        for (page in staying) {
            val list = page.getDictionaryObject(COSName.ANNOTS) as? COSArray ?: continue
            if (list.items().none { it is COSDictionary && isDeadLink(it) }) continue
            page.setItem(COSName.ANNOTS, COSArray().apply { list.filterNot { (it.direct() as? COSDictionary)?.let(::isDeadLink) == true }.forEach { add(it) } })
        }
        document.pages.filter { it.cosObject in leavingPages }.forEach { document.removePage(it) }
        (catalog.getDictionaryObject(COSName.NAMES) as? COSDictionary)?.let { names ->
            (names.getDictionaryObject(COSName.DESTS) as? COSDictionary)?.let { if (!tree(it, COSName.NAMES) { value -> !isGoneDestination(value) }) names.removeItem(COSName.DESTS) }
        }
        (catalog.getDictionaryObject(COSName.DESTS) as? COSDictionary)?.let { old -> old.keySet().toList().forEach { if (isGoneDestination(old.getItem(it))) old.removeItem(it) } }
        sweep()
        PageResources.prune(document, content)
    }

    /**
     * Takes bookmarks to the leaving pages out of the list under [parent] and links the others up again. One
     * with other bookmarks under it stays, and leads to the first of those.
     */
    private fun outline(parent: COSDictionary, seen: MutableSet<COSDictionary>, depth: Int): List<COSDictionary> {
        if (depth > 100) return emptyList()
        val all = mutableListOf<COSDictionary>()
        var item = parent.getDictionaryObject(COSName.FIRST) as? COSDictionary
        while (item != null && seen.add(item)) {
            all += item
            item = item.getDictionaryObject(COSName.NEXT) as? COSDictionary
        }
        if (all.isEmpty()) return all
        val kept = all.filter { child ->
            val under = outline(child, seen, depth + 1)
            if (!isGoneDestination(child.getItem(COSName.DEST)) && !isGone(child.getItem(COSName.A))) return@filter true
            child.removeItem(COSName.DEST)
            child.removeItem(COSName.A)
            val first = under.firstOrNull() ?: return@filter false
            for (key in listOf(COSName.DEST, COSName.A)) first.getItem(key)?.let { child.setItem(key, it) }
            true
        }
        kept.forEachIndexed { index, child ->
            if (index > 0) child.setItem(COSName.PREV, kept[index - 1]) else child.removeItem(COSName.PREV)
            if (index < kept.lastIndex) child.setItem(COSName.NEXT, kept[index + 1]) else child.removeItem(COSName.NEXT)
        }
        if (kept.isEmpty()) {
            listOf(COSName.FIRST, COSName.LAST, COSName.COUNT).forEach { parent.removeItem(it) }
        } else {
            parent.setItem(COSName.FIRST, kept.first())
            parent.setItem(COSName.LAST, kept.last())
            // Shown lines under this one; negative while it is closed.
            val lines = kept.size + kept.sumOf { it.getInt(COSName.COUNT, 0).coerceAtLeast(0) }
            parent.setInt(COSName.COUNT, if (parent.getInt(COSName.COUNT, 0) < 0) -lines else lines)
        }
        return kept
    }

    /** The form's own copy of every value goes with a field, and the options of buttons keep matching their boxes. */
    private fun form() {
        val form = catalog.getDictionaryObject(COSName.ACRO_FORM) as? COSDictionary ?: return
        if (fieldsGone) form.removeItem(COSName.XFA)
        val seen = identitySet<COSDictionary>()
        fun walk(field: COSDictionary) {
            if (!seen.add(field)) return
            val kids = field.getDictionaryObject(COSName.KIDS) as? COSArray ?: return
            val options = field.getDictionaryObject(COSName.OPT) as? COSArray
            if (field.getCOSName(COSName.FT) == COSName.BTN && options != null && options.size() == kids.size()) {
                for (i in kids.size() - 1 downTo 0) if (isGone(kids.get(i))) options.remove(i)
            }
            kids.items().forEach { (it as? COSDictionary)?.let(::walk) }
        }
        form.getDictionaryObject(COSName.FIELDS).items().forEach { (it as? COSDictionary)?.let(::walk) }
    }

    // The structure tree (tagged PDF) -----------------------------------------------------------------

    private enum class Part { Stays, Changed, Goes }

    private fun structure() {
        val root = catalog.getDictionaryObject(COSName.STRUCT_TREE_ROOT) as? COSDictionary ?: return
        try {
            if (element(root, null, identitySet()) == Part.Goes) return dropStructure()
            for ((key, pairs) in listOf(COSName.PARENT_TREE to COSName.NUMS, COSName.ID_TREE to COSName.NAMES)) {
                val node = root.getDictionaryObject(key) as? COSDictionary ?: continue
                val stays = tree(node, pairs) { value ->
                    val list = value.direct() as? COSArray
                    if (list != null) for (i in 0 until list.size()) if ((list.getObject(i) as? COSDictionary) in goneElements) list.set(i, COSNull.NULL)
                    if (list != null) list.items().any { it != null && it != COSNull.NULL } else (value.direct() as? COSDictionary) !in goneElements
                }
                if (!stays) root.removeItem(key)
            }
        } catch (e: Throwable) {
            // A tree too odd or too deep to go through: none of it stays, rather than something forgotten in it.
            goneElements.clear()
            dropStructure()
        }
    }

    private fun dropStructure() {
        structureDropped = true
        Redaction.dropStructure(document)
    }

    /** What of the structure [element] (and of all under it) stays. Its spoken text goes as soon as a part of it does. */
    private fun element(element: COSDictionary, inherited: COSDictionary?, seen: MutableSet<COSDictionary>): Part {
        if (!seen.add(element)) return if (element in goneElements) Part.Goes else Part.Stays
        val own = element.getDictionaryObject(COSName.PG) as? COSDictionary
        val page = own ?: inherited
        val pageGoes = page != null && isGonePage(page)
        val content = element.getItem(COSName.K)
        val children = (content.direct() as? COSArray)?.toList() ?: listOfNotNull(content)
        var changed = false
        val kept = COSArray()
        for (child in children) {
            val part = when (val it = child.direct()) {
                is COSNumber -> if (pageGoes) Part.Goes else Part.Stays
                is COSDictionary -> when (it.getCOSName(COSName.TYPE)?.name) {
                    "MCR" -> if ((it.getDictionaryObject(COSName.PG) as? COSDictionary)?.let(::isGonePage) ?: pageGoes) Part.Goes else Part.Stays
                    "OBJR" -> {
                        val target = it.getDictionaryObject(COSName.OBJ) as? COSDictionary
                        if ((target != null && (isGone(target) || isDeadLink(target))) || (it.getDictionaryObject(COSName.PG) as? COSDictionary)?.let(::isGonePage) == true) Part.Goes else Part.Stays
                    }
                    else -> element(it, page, seen)
                }
                else -> Part.Stays
            }
            if (part != Part.Goes) kept.add(child)
            if (part != Part.Stays) changed = true
        }
        if (kept.size() == 0 && (changed || pageGoes)) {
            goneElements += element
            return Part.Goes
        }
        if (own != null && pageGoes) element.removeItem(COSName.PG)
        if (!changed) return Part.Stays
        element.setItem(COSName.K, kept)
        listOf(COSName.ACTUAL_TEXT, COSName.ALT, COSName.E, COSName.T).forEach { element.removeItem(it) }
        return Part.Changed
    }

    /** Filters a name or number tree by its values. False when nothing is left of it. */
    private fun tree(node: COSDictionary, pairs: COSName, depth: Int = 0, stays: (COSBase?) -> Boolean): Boolean {
        if (depth > 50) return false
        val list = node.getDictionaryObject(pairs) as? COSArray
        if (list != null) for (i in (list.size() / 2 - 1) downTo 0) {
            if (!stays(list.get(i * 2 + 1))) {
                list.remove(i * 2 + 1)
                list.remove(i * 2)
            }
        }
        val kids = node.getDictionaryObject(COSName.KIDS) as? COSArray
        if (kids != null) for (i in kids.size() - 1 downTo 0) {
            if ((kids.getObject(i) as? COSDictionary)?.let { tree(it, pairs, depth + 1, stays) } != true) kids.remove(i)
        }
        val first = list?.takeIf { it.size() > 1 }?.get(0) ?: kids.items().firstOrNull().limits()?.get(0)
        val last = list?.takeIf { it.size() > 1 }?.let { it.get(it.size() / 2 * 2 - 2) } ?: kids.items().lastOrNull().limits()?.get(1)
        if (node.containsKey(COSName.LIMITS) && first != null && last != null) node.setItem(COSName.LIMITS, COSArray().apply { add(first); add(last) })
        return (list?.size() ?: 0) > 1 || (kids?.size() ?: 0) > 0
    }

    private fun COSBase?.limits(): COSArray? = ((this as? COSDictionary)?.getDictionaryObject(COSName.LIMITS) as? COSArray)?.takeIf { it.size() == 2 }

    /** Goes through all of the document and removes every link to what left it that is still there. */
    private fun sweep() {
        val seen = identitySet<COSBase>()
        val waiting = ArrayDeque<COSBase>()
        waiting += document.document.trailer
        while (waiting.isNotEmpty()) {
            val node = waiting.removeLast()
            if (!seen.add(node)) continue
            when (node) {
                is COSDictionary -> for (key in node.keySet().toList()) {
                    val value = node.getItem(key)
                    if (isGone(value) || (key == COSName.DEST && isGoneDestination(value)) || (structureDropped && key == StructDestination)) node.removeItem(key) else waiting.addContainer(value)
                }
                is COSArray -> for (i in node.size() - 1 downTo 0) {
                    val value = node.get(i)
                    if (isGone(value)) node.remove(i) else waiting.addContainer(value)
                }
            }
        }
    }

    private fun ArrayDeque<COSBase>.addContainer(value: COSBase?) {
        val it = value.direct()
        if (it is COSDictionary || it is COSArray) addLast(it)
    }
}
