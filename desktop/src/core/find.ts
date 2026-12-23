// Finding a phrase in a page's text. pdf.js gives the text in pieces (a line, a word, a few letters): the pieces are
// joined, a line's end counting as a space, so a phrase is found wherever it is cut.

/** A piece of a page's text, as pdf.js gives it (the parts needed here). */
export type TextPiece = { str: string; hasEOL?: boolean };
/** The characters `from` up to `to` of one piece. */
export type PieceRange = { piece: number; from: number; to: number };

/** Lower case, letter by letter (so a letter's place is never lost), with every run of white space as one space. */
const plain = (text: string) => [...text].map((c) => c.toLowerCase()).join('').replace(/\s+/g, ' ');

/** Where `query` is in the pieces (ignoring case and how the white space is made): the pieces' parts, for each match. */
export function findText(pieces: TextPiece[], query: string): PieceRange[][] {
  const needle = plain(query.trim());
  if (!needle) return [];
  let text = '';
  /** For each character of `text`: the piece it is from and the characters of the piece it stands for. */
  const from: PieceRange[] = [];
  const add = (lower: string, range: PieceRange) => {
    if (/^\s+$/.test(lower)) {
      if (text.endsWith(' ')) return;
      lower = ' ';
    }
    text += lower;
    for (let i = 0; i < lower.length; i++) from.push(range);
  };
  pieces.forEach(({ str, hasEOL }, piece) => {
    let at = 0;
    for (const c of str) add(c.toLowerCase(), { piece, from: at, to: (at += c.length) });
    if (hasEOL) add(' ', { piece, from: at, to: at });
  });
  const matches: PieceRange[][] = [];
  for (let at = text.indexOf(needle); at !== -1; at = text.indexOf(needle, at + needle.length)) {
    const ranges: PieceRange[] = [];
    for (const { piece, from: start, to } of from.slice(at, at + needle.length)) {
      const last = ranges[ranges.length - 1];
      if (last?.piece === piece) last.to = to;
      else ranges.push({ piece, from: start, to });
    }
    matches.push(ranges.filter((r) => pieces[r.piece].str.slice(r.from, r.to).trim()));
  }
  return matches;
}
