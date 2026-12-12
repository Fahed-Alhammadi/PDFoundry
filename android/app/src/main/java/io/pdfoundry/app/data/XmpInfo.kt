package io.pdfoundry.app.data

import org.w3c.dom.Element
import org.w3c.dom.Node
import java.io.ByteArrayOutputStream
import javax.xml.parsers.DocumentBuilderFactory
import javax.xml.transform.OutputKeys
import javax.xml.transform.TransformerFactory
import javax.xml.transform.dom.DOMSource
import javax.xml.transform.stream.StreamResult

/**
 * Keeps a document's XMP metadata in step with Document Info: the title, author, subject and keywords
 * (dc:title, dc:creator, dc:description, pdf:Keywords) are replaced, added or removed; everything else in
 * the XMP stays. Readers that prefer XMP (most do) then show what was entered.
 */
internal object XmpInfo {
    private const val RDF = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    private const val DC = "http://purl.org/dc/elements/1.1/"
    private const val PDF = "http://ns.adobe.com/pdf/1.3/"
    private const val XML = "http://www.w3.org/XML/1998/namespace"
    private const val XMLNS = "http://www.w3.org/2000/xmlns/"

    private enum class Shape { Alt, Seq, Text }

    private class Property(val namespace: String, val prefix: String, val name: String, val shape: Shape, val value: String?)

    /**
     * The XMP with the four properties set (null values removed), or null when it can't be read or holds no
     * rdf:RDF: then it is left as it is.
     */
    fun update(xmp: ByteArray, title: String?, author: String?, subject: String?, keywords: String?): ByteArray? = runCatching {
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
            isExpandEntityReferences = false
        }
        runCatching { factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
        val document = factory.newDocumentBuilder().parse(xmp.inputStream())
        val rdf = document.getElementsByTagNameNS(RDF, "RDF").item(0) as? Element ?: return null
        val properties = listOf(
            Property(DC, "dc", "title", Shape.Alt, title),
            Property(DC, "dc", "creator", Shape.Seq, author),
            Property(DC, "dc", "description", Shape.Alt, subject),
            Property(PDF, "pdf", "Keywords", Shape.Text, keywords)
        )
        val descriptions = children(rdf).filter { it.namespaceURI == RDF && it.localName == "Description" }
        for (property in properties) {
            var home: Element? = null
            for (description in descriptions) {
                // Written as an attribute (simple values): changed in place, or removed.
                description.getAttributeNodeNS(property.namespace, property.name)?.let { attribute ->
                    if (property.shape == Shape.Text && property.value != null && home == null) {
                        attribute.value = property.value
                        home = description
                    } else {
                        description.removeAttributeNode(attribute)
                        if (home == null) home = description
                    }
                }
                children(description).filter { it.namespaceURI == property.namespace && it.localName == property.name }.forEach {
                    if (home == null) home = description
                    description.removeChild(it)
                }
            }
            val value = property.value ?: continue
            if (home?.getAttributeNodeNS(property.namespace, property.name) != null) continue
            val target = home ?: descriptions.firstOrNull { declares(it, property.namespace) } ?: run {
                val added = document.createElementNS(RDF, qualified(rdf, RDF, "rdf", "Description"))
                added.setAttributeNS(RDF, qualified(rdf, RDF, "rdf", "about"), descriptions.firstOrNull()?.getAttributeNS(RDF, "about").orEmpty())
                rdf.appendChild(added)
                added
            }
            val prefix = target.lookupPrefix(property.namespace) ?: property.prefix.also {
                target.setAttributeNS(XMLNS, "xmlns:$it", property.namespace)
            }
            val element = document.createElementNS(property.namespace, "$prefix:${property.name}")
            when (property.shape) {
                Shape.Text -> element.textContent = value
                Shape.Alt, Shape.Seq -> {
                    val container = document.createElementNS(RDF, qualified(target, RDF, "rdf", if (property.shape == Shape.Alt) "Alt" else "Seq"))
                    val item = document.createElementNS(RDF, qualified(target, RDF, "rdf", "li"))
                    if (property.shape == Shape.Alt) item.setAttributeNS(XML, "xml:lang", "x-default")
                    item.textContent = value
                    container.appendChild(item)
                    element.appendChild(container)
                }
            }
            target.appendChild(element)
        }
        val out = ByteArrayOutputStream()
        TransformerFactory.newInstance().newTransformer().apply {
            setOutputProperty(OutputKeys.OMIT_XML_DECLARATION, "yes")
            setOutputProperty(OutputKeys.ENCODING, "UTF-8")
        }.transform(DOMSource(document), StreamResult(out))
        out.toByteArray()
    }.getOrNull()

    private fun children(element: Element): List<Element> {
        val nodes = element.childNodes
        return (0 until nodes.length).mapNotNull { nodes.item(it).takeIf { node -> node.nodeType == Node.ELEMENT_NODE } as? Element }
    }

    private fun declares(element: Element, namespace: String) = element.lookupPrefix(namespace) != null &&
        (0 until element.attributes.length).any { element.attributes.item(it).nodeValue == namespace }

    private fun qualified(context: Element, namespace: String, fallback: String, name: String): String {
        val prefix = context.lookupPrefix(namespace) ?: fallback
        return "$prefix:$name"
    }
}
