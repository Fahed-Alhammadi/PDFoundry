package io.pdfoundry.app.data

import android.graphics.RectF
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNumber
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionGoTo
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionLaunch
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionRemoteGoTo
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionURI
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotationLink
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDNamedDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageFitRectangleDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageFitWidthDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination

/** Where a link leads. */
sealed interface LinkTarget {
    /** A page of the same document, [y] (a fraction) down from its top. */
    data class Page(val page: Int, val y: Float = 0f) : LinkTarget
    /** A web or mail address: http, https or mailto, nothing else. */
    data class Address(val url: String) : LinkTarget
    /** Nowhere the app goes; [reason] says why. */
    data class Nowhere(val reason: String) : LinkTarget
}

/** A link on a page: the places to tap (fractions of the displayed page), one for each line of its text. */
data class PageLink(val areas: List<RectF>, val target: LinkTarget)

internal object Links {
    private val openable = Regex("(https?|mailto):.+", RegexOption.IGNORE_CASE)

    /** Every page's links, by page index (pages without links are left out). */
    fun read(document: PDDocument): Map<Int, List<PageLink>> {
        val pages = HashMap<COSDictionary, Int>()
        document.pages.forEachIndexed { index, page -> pages.putIfAbsent(page.cosObject, index) }
        val named = HashMap<String, PDPageDestination?>()

        fun page(destination: PDDestination?): LinkTarget {
            val found = when (destination) {
                is PDNamedDestination -> destination.namedDestination?.let { name -> named.getOrPut(name) { runCatching { document.documentCatalog.findNamedDestinationPage(destination) }.getOrNull() } }
                else -> destination as? PDPageDestination
            }
            val index = when (val first = found?.cosObject?.getObject(0)) {
                is COSDictionary -> pages[first]
                // Not by the book, but some programs write the page's number.
                is COSNumber -> first.intValue().takeIf { it in 0 until document.numberOfPages }
                else -> null
            } ?: return LinkTarget.Nowhere("This link doesn't lead anywhere in this document.")
            val (left, top) = when (found) {
                is PDPageXYZDestination -> found.left to found.top
                is PDPageFitWidthDestination -> 0 to found.top
                is PDPageFitRectangleDestination -> found.left to found.top
                else -> 0 to -1
            }
            // Below zero: the destination does not say.
            if (top < 0) return LinkTarget.Page(index)
            val frame = PageFrame(document.getPage(index))
            return LinkTarget.Page(index, (1f - frame.display(left.coerceAtLeast(0).toFloat(), top.toFloat())[1] / frame.height).coerceIn(0f, 0.98f))
        }

        fun target(link: PDAnnotationLink): LinkTarget? {
            link.destination?.let { return page(it) }
            return when (val action = link.action) {
                is PDActionGoTo -> page(action.destination)
                is PDActionURI -> action.uri?.trim().orEmpty().let { if (openable.matches(it)) LinkTarget.Address(it) else LinkTarget.Nowhere(OTHER) }
                is PDActionRemoteGoTo, is PDActionLaunch -> LinkTarget.Nowhere(OTHER)
                else -> null
            }
        }

        val found = HashMap<Int, List<PageLink>>()
        document.pages.forEachIndexed { index, page ->
            val frame by lazy { PageFrame(page) }
            val links = runCatching { page.annotations }.getOrDefault(emptyList()).filterIsInstance<PDAnnotationLink>().mapNotNull { link ->
                val target = if (link.isHidden || link.isNoView) null else runCatching { target(link) }.getOrNull()
                target?.let { areas(link, frame).ifEmpty { null }?.let { areas -> PageLink(areas, target) } }
            }
            if (links.isNotEmpty()) found[index] = links
        }
        return found
    }

    private const val OTHER = "PDFoundry opens only web and mail links."

    private fun areas(link: PDAnnotationLink, frame: PageFrame): List<RectF> {
        val whole = link.rectangle?.let { frame.fractions(it) } ?: return emptyList()
        val quads = link.cosObject.getDictionaryObject(COSName.getPDFName("QuadPoints")).floatsOrNull() ?: floatArrayOf()
        val lines = (0 until quads.size / 8).map { quad ->
            val corners = (0 until 4).map { frame.display(quads[quad * 8 + it * 2], quads[quad * 8 + it * 2 + 1]) }
            RectF(corners.minOf { it[0] } / frame.width, 1f - corners.maxOf { it[1] } / frame.height, corners.maxOf { it[0] } / frame.width, 1f - corners.minOf { it[1] } / frame.height)
        }
        // By the book the lines lie inside the link's rectangle, or they don't count.
        fun inside(line: RectF) = line.width() > 0f && line.height() > 0f && line.left >= whole.left - 0.01f && line.right <= whole.right + 0.01f && line.top >= whole.top - 0.01f && line.bottom <= whole.bottom + 0.01f
        return if (lines.isNotEmpty() && lines.all(::inside)) lines else listOf(whole)
    }
}
