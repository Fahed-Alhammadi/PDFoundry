// The facts of Document Info as the document's XMP metadata repeats them: most readers show those. Setting one replaces
// or removes it there too, whether it is written as an element or as an attribute; everything else stays as it is,
// letter for letter (a small reader of tags, no DOM: the tests run it in node). The same as Android's XmpInfo.kt.

const RDF = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#';
const DC = 'http://purl.org/dc/elements/1.1/';
const PDF = 'http://ns.adobe.com/pdf/1.3/';

/** The facts to change. An empty one is removed; one that is not given is left alone. */
export type XmpFacts = { title?: string; author?: string; subject?: string; keywords?: string };

type Property = { space: string; prefix: string; name: string; list: 'Alt' | 'Seq' | 'Bag' | null; values: string[]; onlyIfThere?: boolean };

function propertiesOf({ title, author, subject, keywords }: XmpFacts): Property[] {
  const one = (value: string) => (value ? [value] : []);
  return [
    ...(title === undefined ? [] : [{ space: DC, prefix: 'dc', name: 'title', list: 'Alt', values: one(title) } as const]),
    ...(author === undefined ? [] : [{ space: DC, prefix: 'dc', name: 'creator', list: 'Seq', values: one(author) } as const]),
    ...(subject === undefined ? [] : [{ space: DC, prefix: 'dc', name: 'description', list: 'Alt', values: one(subject) } as const]),
    ...(keywords === undefined ? [] : [
      { space: PDF, prefix: 'pdf', name: 'Keywords', list: null, values: one(keywords) } as const,
      // The keywords once more, one by one: kept in step where a document has them.
      { space: DC, prefix: 'dc', name: 'subject', list: 'Bag', values: keywords.split(/[,;،؛]/).map((word) => word.trim()).filter(Boolean), onlyIfThere: true } as const,
    ]),
  ];
}

type Names = Record<string, string>;
type Tag = { name: string; start: number; end: number; names: Names };
/** An rdf:Description: where its start tag ends, and whether that is all of it (`<…/>`). */
type Description = { tag: Tag; empty: boolean };

/** The namespace and local name of a name with or without a prefix. */
function resolve(name: string, names: Names): [string | undefined, string] {
  const at = name.indexOf(':');
  return at < 0 ? [names[''], name] : [names[name.slice(0, at)], name.slice(at + 1)];
}

const escaped = (text: string) => text.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\ufffe\uffff]/g, '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

/** The XMP with these facts changed; the same text when it can't be read or has no place for them. */
export function updateXmp(xmp: string, facts: XmpFacts): string {
  const properties = propertiesOf(facts);
  const wanted = (space: string | undefined, name: string) => properties.findIndex((p) => p.space === space && p.name === name);
  const edits: { start: number; end: number; text: string }[] = [];
  const homes: (Description | undefined)[] = properties.map(() => undefined);
  const descriptions: Description[] = [];
  let rdf: { name: string; names: Names; close: number } | null = null;

  const open: Tag[] = [];
  const isRdf = (tag: Tag | undefined, name: string) => {
    const [space, local] = tag ? resolve(tag.name, tag.names) : [];
    return space === RDF && local === name;
  };
  /** An element has ended: when it is one of the facts, it goes. */
  const ended = (tag: Tag, end: number) => {
    if (!isRdf(open.at(-1), 'Description') || !isRdf(open.at(-2), 'RDF')) return;
    const at = wanted(...resolve(tag.name, tag.names));
    if (at < 0) return;
    homes[at] ??= descriptions.at(-1);
    edits.push({ start: tag.start, end, text: '' });
  };
  const token = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|<\/([^\s<>/]+)\s*>|<([^\s<>/!?]+)((?:\s+[^\s<>/=]+\s*=\s*(?:"[^"<]*"|'[^'<]*'))*)\s*(\/?)>|</g;
  for (const found of xmp.matchAll(token)) {
    const [all, closed, name, attributes, slash] = found;
    const [start, end] = [found.index, found.index + all.length];
    if (all === '<') return xmp; // not well-formed, or a document type
    if (closed) {
      const tag = open.pop();
      if (tag?.name !== closed) return xmp;
      if (isRdf(tag, 'RDF')) rdf = { name: tag.name, names: tag.names, close: start };
      ended(tag, end);
    }
    if (!name) continue;
    const written = [...attributes.matchAll(/\s+([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g)]
      .map((a) => ({ key: a[1], value: a[2] ?? a[3], start: start + 1 + name.length + a.index, end: start + 1 + name.length + a.index + a[0].length }));
    const names = { ...open.at(-1)?.names };
    for (const { key, value } of written) if (key === 'xmlns' || key.startsWith('xmlns:')) names[key.slice(6)] = value;
    const tag = { name, start, end, names };
    if (isRdf(tag, 'Description') && isRdf(open.at(-1), 'RDF')) {
      const description = { tag, empty: slash === '/' };
      descriptions.push(description);
      for (const a of written) {
        const at = a.key.includes(':') ? wanted(...resolve(a.key, names)) : -1;
        if (at < 0) continue;
        homes[at] ??= description;
        edits.push({ start: a.start, end: a.end, text: '' });
      }
    }
    if (slash) ended(tag, end);
    else open.push(tag);
  }
  if (!rdf || open.length) return xmp;

  const added = new Map<Description | null, string>();
  properties.forEach((property, i) => {
    const { space, prefix, name, list, values, onlyIfThere } = property;
    if (!values.length || (onlyIfThere && !homes[i])) return;
    const home = homes[i] ?? descriptions[0] ?? null;
    const names = home?.tag.names ?? rdf!.names;
    const known = Object.keys(names).find((key) => key && names[key] === space);
    const element = `${known ?? prefix}:${name}`;
    const own = rdf!.name.replace(/[^:]*$/, ''); // what the document calls rdf
    const inside = !list ? escaped(values[0])
      : `<${own}${list}>${values.map((value) => `<${own}li${list === 'Alt' ? ' xml:lang="x-default"' : ''}>${escaped(value)}</${own}li>`).join('')}</${own}${list}>`;
    added.set(home, `${added.get(home) ?? ''}<${element}${known ? '' : ` xmlns:${prefix}="${space}"`}>${inside}</${element}>`);
  });
  for (const [home, text] of added) {
    if (!home) {
      const own = rdf.name.replace(/[^:]*$/, '');
      edits.push({ start: rdf.close, end: rdf.close, text: `<${own}Description ${own || 'rdf:'}about=""${own ? '' : ` xmlns:rdf="${RDF}"`}>${text}</${own}Description>` });
    } else if (home.empty) edits.push({ start: home.tag.end - 2, end: home.tag.end, text: `>${text}</${home.tag.name}>` });
    else edits.push({ start: home.tag.end, end: home.tag.end, text });
  }
  let out = '';
  let at = 0;
  for (const edit of edits.sort((a, b) => a.start - b.start || a.end - b.end)) {
    out += xmp.slice(at, edit.start) + edit.text;
    at = edit.end;
  }
  return out + xmp.slice(at);
}
