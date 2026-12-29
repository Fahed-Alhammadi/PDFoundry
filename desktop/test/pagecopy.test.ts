// Pages that go into another document, or out of one (src/core/pagecopy.ts): nothing of a page that is left out may
// be in the result, whatever pointed to it, and what belongs to the pages that stay (form fields, links, Contents)
// keeps working.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNumber, PDFRef, PDFSignature, PDFString, StandardFonts } from '@cantoo/pdf-lib';
import type { PDFObject } from '@cantoo/pdf-lib';
import * as pdf from '../src/core/pdf.ts';
import { addOutline, readOutline } from '../src/core/outline.ts';
import { annotations, pageTexts, subtype, traces } from './helpers.ts';

const N = PDFName.of;
const save = (doc: PDFDocument) => doc.save({ updateFieldAppearances: false });

/** Three pages; the word of each one is in its text and in everything that can point to it. */
const WORDS = ['Alphaword', 'Bravoword', 'Charlieword'];

async function tangled(): Promise<Uint8Array> {
  const doc = await PDFDocument.create();
  const { context, catalog } = doc;
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const pages = WORDS.map((word) => {
    const page = doc.addPage([300, 400]);
    page.drawText(word, { x: 20, y: 300, size: 12, font });
    return page;
  });
  const refs = pages.map((p) => p.ref);
  // One resource list for all pages, naming a drawing (a form) of each.
  const xobjects = context.obj({}) as PDFDict;
  WORDS.forEach((word, i) => xobjects.set(N(`Fm${i}`), context.register(context.formXObject([], { BBox: [0, 0, 9, 9], Resources: {}, Note: PDFString.of(`${word} drawing`) } as never))));
  const shared = context.register(context.obj({ Font: { F1: font.ref }, ExtGState: {}, XObject: xobjects }));
  pages.forEach((page, i) => {
    page.node.set(N('Contents'), context.register(context.flateStream(`BT /F1 12 Tf 20 300 Td (${WORDS[i]}) Tj ET /Fm${i} Do`)));
    page.node.delete(N('Resources'));
  });
  catalog.Pages().set(N('Resources'), shared); // inherited, as many files do it
  // Links from page 1: straight, by action, by name, and by old-style name. And one to page 1 itself.
  const link = (entries: Record<string, unknown>) => context.register(context.obj({ Type: 'Annot', Subtype: 'Link', Rect: [0, 0, 10, 10], P: refs[0], ...entries } as never));
  const links = [
    link({ Dest: [refs[1], 'Fit'] }), link({ A: { S: 'GoTo', D: [refs[2], 'Fit'] } }), link({ Dest: PDFString.of('chapter-two') }), link({ Dest: 'OldTwo' }),
    link({ Dest: [refs[0], 'Fit'] }), link({ A: { S: 'URI', URI: PDFString.of('https://example.com/') } }),
  ];
  // A comment on page 1 that says it is on page 2.
  const lost = context.register(context.obj({ Type: 'Annot', Subtype: 'Text', Rect: [0, 0, 10, 10], P: refs[1], Contents: PDFString.of('A note') } as never));
  pages[0].node.set(N('Annots'), context.obj([...links, lost]));
  catalog.set(N('Names'), context.obj({ Dests: { Kids: [context.register(context.obj({ Limits: [PDFString.of('chapter-one'), PDFString.of('chapter-two')], Names: [PDFString.of('chapter-one'), [refs[0], 'Fit'], PDFString.of('chapter-two'), { D: [refs[1], 'Fit'] }] } as never))] } } as never));
  catalog.set(N('Dests'), context.obj({ OldOne: [refs[0], 'Fit'], OldTwo: [refs[1], 'Fit'] }));
  catalog.set(N('OpenAction'), context.obj([refs[2], 'Fit']));
  // A field on every page of its own, and one with a box on pages 1 and 2.
  const form = doc.getForm();
  WORDS.forEach((word, i) => {
    const field = form.createTextField(`own${i}`);
    field.setText(`${word} value`);
    field.addToPage(pages[i], { x: 20, y: 100, width: 100, height: 20 });
  });
  const both = form.createTextField('both');
  both.addToPage(pages[0], { x: 20, y: 50, width: 100, height: 20 });
  both.addToPage(pages[1], { x: 20, y: 50, width: 100, height: 20 });
  // The tagged structure repeats the text; article threads run through all pages.
  const element = context.register(context.obj({ Type: 'StructElem', S: 'P', Pg: refs[1], ActualText: PDFString.of(`${WORDS[1]} spoken`) } as never));
  catalog.set(N('StructTreeRoot'), context.register(context.obj({ Type: 'StructTreeRoot', K: [element] })));
  const bead = context.register(context.obj({ P: refs[1], R: [0, 0, 1, 1], T: { I: { Title: PDFString.of(`${WORDS[1]} thread`) } } } as never));
  pages[0].node.set(N('B'), context.obj([bead]));
  return addOutline(await save(doc), [
    { title: `${WORDS[0]} heading`, page: 0, items: [{ title: `${WORDS[1]} below one`, page: 1 }] },
    { title: `${WORDS[1]} heading`, page: 1, items: [{ title: `${WORDS[0]} below two`, page: 0 }] },
    { title: `${WORDS[2]} heading`, page: 2 },
  ]);
}

/** Every place a word is in: the streams, and every object as written (texts in dictionaries). */
async function left(bytes: Uint8Array, word: string): Promise<string[]> {
  const doc = await PDFDocument.load(bytes, { updateMetadata: false });
  const objects = doc.context.enumerateIndirectObjects().map(([ref, o]) => `${ref} ${o}`);
  const hex = PDFHexString.fromText(word).asString().slice(4);
  return [...(await traces(bytes, word)), ...objects.filter((o) => o.includes(word) || o.toUpperCase().includes(hex.toUpperCase()))];
}

async function outlineOf(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const doc = await pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
  const out = await readOutline(doc as never);
  await doc.loadingTask.destroy();
  return out;
}

test('the fixture has every word in many places', async () => {
  const bytes = await tangled();
  for (const word of WORDS) assert.ok((await left(bytes, word)).length >= 5, word);
});

test('an extracted page brings nothing of the pages it points to', async () => {
  const out = await pdf.extract(await tangled(), [0]);
  assert.match((await pageTexts(out))[0], /Alphaword/);
  assert.deepEqual(await left(out, WORDS[1]), []);
  assert.deepEqual(await left(out, WORDS[2]), []);
  const doc = await PDFDocument.load(out);
  assert.equal(doc.getPageCount(), 1);
  assert.deepEqual(annotations(doc).map(subtype).sort(), ['Link', 'Link', 'Text', 'Widget', 'Widget'], 'the link to itself, the web link, the comment and the fields stay');
  for (const annot of annotations(doc)) assert.equal(annot.get(N('P')), doc.getPage(0).ref);
  assert.deepEqual((await outlineOf(out)).map((e) => [e.title, e.page]), [['Alphaword heading', 0], ['Alphaword below two', 0]]);
});

test('every part of a split has only its own pages', async () => {
  const parts = await pdf.split(await tangled(), [[0], [1], [2]]);
  for (const [i, part] of parts.entries()) {
    assert.match((await pageTexts(part))[0], new RegExp(WORDS[i]));
    for (const other of WORDS.filter((w) => w !== WORDS[i])) assert.deepEqual(await left(part, other), [], `${other} in part ${i + 1}`);
  }
});

test('a deleted page is gone from the file, and the rest of the document stays', async () => {
  const out = await pdf.deletePages(await tangled(), [1]);
  assert.deepEqual(await left(out, WORDS[1]), []);
  const doc = await PDFDocument.load(out);
  assert.equal(doc.getPageCount(), 2);
  assert.deepEqual(doc.getForm().getFields().map((f) => f.getName()).sort(), ['both', 'own0', 'own2']);
  assert.equal(doc.getForm().getTextField('both').acroField.getWidgets().length, 1);
  assert.deepEqual((await outlineOf(out)).map((e) => [e.title, e.page]), [['Alphaword heading', 0], ['Alphaword below two', 0], ['Charlieword heading', 1]]);
  assert.ok(doc.catalog.has(N('OpenAction')), 'it opens on page 3, which is still there');
  assert.ok(doc.catalog.lookup(N('Dests'), PDFDict).has(N('OldOne')) && !doc.catalog.lookup(N('Dests'), PDFDict).has(N('OldTwo')));
  const names = doc.catalog.lookup(N('Names'), PDFDict).lookup(N('Dests'), PDFDict).lookup(N('Names'), PDFArray);
  assert.deepEqual([names.size(), (names.get(0) as PDFString).decodeText()], [2, 'chapter-one']);
});

test('deleting keeps the title and author, and a page an older version left behind goes too', async () => {
  const doc = await PDFDocument.load(await tangled());
  doc.setTitle('Report');
  const { ref, node } = doc.getPage(1);
  doc.removePage(1); // as versions up to 3.0.2 did it: still reachable through links
  doc.context.assign(ref, node);
  const old = await save(doc);
  assert.ok((await left(old, WORDS[1])).length);
  const out = await pdf.deletePages(old, [1]);
  assert.deepEqual(await left(out, WORDS[1]), []);
  assert.equal((await PDFDocument.load(out, { updateMetadata: false })).getTitle(), 'Report');
});

test('a moved page is the same page: its fields, links to it and its Contents entry go on working', async () => {
  const moved = await pdf.movePage(await tangled(), 0, 2);
  assert.deepEqual((await pageTexts(moved)).map((t) => t.split(' ')[0]), ['Bravoword', 'Charlieword', 'Alphaword']);
  assert.equal((await pdf.fields(moved)).find((f) => f.name === 'own0')?.page, 2);
  const filled = await pdf.fillFields(moved, { own0: 'CHANGED' });
  const doc = await PDFDocument.load(filled);
  const widget = annotations(doc, 2).find((a) => subtype(a) === 'Widget')!;
  assert.equal(doc.getForm().getTextField('own0').acroField.getWidgets()[0].dict, widget, 'the box on the page is the field’s box');
  assert.deepEqual((await outlineOf(filled)).map((e) => e.page), [2, 0, 1]);
  assert.equal(doc.getPage(2).node.Annots()!.size(), 9, 'no link was lost');
  // Back again: as before.
  assert.deepEqual((await outlineOf(await pdf.movePage(filled, 2, 0))).map((e) => e.page), [0, 1, 2]);
});

test('a page moved to another branch of the page tree keeps its size and rotation', async () => {
  const doc = await PDFDocument.create();
  for (let i = 0; i < 2; i++) doc.addPage([300, 400]);
  // Page 2 moves into a branch that turns its pages.
  const { context, catalog } = doc;
  const [first, second] = doc.getPages();
  const rootRef = catalog.get(N('Pages')) as PDFRef;
  const branch = context.register(context.obj({ Type: 'Pages', Kids: [second.ref], Count: 1, Rotate: 90, CropBox: [0, 0, 50, 50], Parent: rootRef }));
  second.node.set(N('Parent'), branch);
  catalog.Pages().set(N('Kids'), context.obj([branch, first.ref]));
  const out = await PDFDocument.load(await pdf.movePage(await save(doc), 1, 0));
  assert.deepEqual(out.getPages().map((p) => [p.getRotation().angle, p.getCropBox().width]), [[0, 300], [90, 50]]);
});

test('a field on a duplicated page is one field shown twice, and both boxes get what is typed', async () => {
  for (const merged of [false, true]) {
    let bytes = await tangled();
    if (merged) {
      // The way most form makers write it: the field and its only box are one object.
      const doc = await PDFDocument.load(bytes);
      const field = doc.getForm().getTextField('own0').acroField;
      const [box] = field.getWidgets();
      for (const [key, value] of field.dict.entries()) if (key !== N('Kids')) box.dict.set(key, value);
      box.dict.delete(N('Parent'));
      const fields = doc.catalog.getAcroForm()!.Fields()!;
      fields.set(fields.asArray().findIndex((f) => doc.context.lookup(f) === field.dict), doc.context.getObjectRef(box.dict)!);
      bytes = await save(doc);
    }
    const out = await pdf.fillFields(await pdf.duplicatePages(bytes, [0]), { own0: 'BOTHBOXES' });
    const doc = await PDFDocument.load(out);
    assert.equal(doc.getPageCount(), 4);
    const field = doc.getForm().getTextField('own0');
    assert.equal(field.getText(), 'BOTHBOXES');
    assert.equal(field.acroField.getWidgets().length, 2);
    assert.deepEqual((await pdf.fields(out)).filter((f) => f.name === 'own0').map((f) => f.page), [0, 1]);
    // Again, and from the copy: still one field.
    assert.equal((await pdf.fields(await pdf.duplicatePages(out, [1]))).filter((f) => f.name === 'own0').length, 3);
  }
});

test('a mark on a duplicated page is its own: deleting it leaves the original', async () => {
  const doc = await PDFDocument.create();
  doc.addPage([300, 400]);
  const marked = await pdf.ink(await save(doc), 0, [{ points: [{ x: 0.1, y: 0.1 }, { x: 0.5, y: 0.5 }], color: '#000000', width: 0.01 }]);
  let bytes = await pdf.duplicatePages(marked, [0]);
  const [mark] = await pdf.marks(bytes, 1);
  bytes = await pdf.deleteMark(bytes, 1, mark.id);
  assert.equal((await pdf.marks(bytes, 1)).length, 0);
  const out = await PDFDocument.load(bytes);
  const [original] = annotations(out, 0);
  assert.ok(out.context.lookup(original.lookup(N('AP'), PDFDict).get(N('N'))), 'its drawing is still there');
});

test('merged forms can be filled, each with its own values, and Contents lists both', async () => {
  const [a, b] = [await tangled(), await pdf.fillFields(await tangled(), { own0: 'Second person' })];
  const merged = await pdf.merge([a, b]);
  const names = [...new Set((await pdf.fields(merged)).map((f) => f.name))];
  assert.deepEqual(names.sort(), ['both', 'both (2)', 'own0', 'own0 (2)', 'own1', 'own1 (2)', 'own2', 'own2 (2)']);
  const out = await pdf.fillFields(merged, { own0: 'First person' });
  const value = async (name: string) => (await pdf.fields(out)).find((f) => f.name === name)!;
  assert.deepEqual([(await value('own0')).value, (await value('own0')).page], ['First person', 0]);
  assert.deepEqual([(await value('own0 (2)')).value, (await value('own0 (2)')).page], ['Second person', 3]);
  assert.deepEqual((await outlineOf(merged)).map((e) => e.page), [0, 1, 2, 3, 4, 5]);
  // Names of places are the same in both files: each link goes to its own file's page.
  const doc = await PDFDocument.load(merged);
  const target = (page: number) => (annotations(doc, page).filter((x) => subtype(x) === 'Link')[2].lookup(N('Dest'), PDFArray).get(0));
  assert.deepEqual([target(0), target(3)], [doc.getPage(1).ref, doc.getPage(4).ref]);
});

test('extracted fields can be filled; radio buttons cut from their group keep their own option', async () => {
  const doc = await PDFDocument.create();
  const pages = [doc.addPage([300, 400]), doc.addPage([300, 400])];
  const group = doc.getForm().createRadioGroup('size');
  group.addOptionToPage('S', pages[0], { x: 10, y: 10 });
  group.addOptionToPage('M', pages[1], { x: 10, y: 10 });
  group.addOptionToPage('L', pages[1], { x: 40, y: 10 });
  const out = await pdf.extract(await save(doc), [1]);
  assert.deepEqual((await pdf.fields(out))[0].options, ['M', 'L']);
  const filled = (await PDFDocument.load(await pdf.fillFields(out, { size: 'L' }))).getForm().getRadioGroup('size');
  assert.equal(filled.getSelected(), 'L');
  assert.equal(filled.acroField.getWidgets()[1].getAppearanceState()?.decodeText(), '2');
});

test('an option, a font or a drawing may have any name, also one that is a key elsewhere', async () => {
  // Export values as form makers write them: South Dakota, Sweden, and words that are keys in other places.
  const states = ['NY', 'SD', 'SE', 'Dest', 'PieceInfo', 'StructParent'];
  const doc = await PDFDocument.create();
  const page = doc.addPage([300, 400]);
  doc.addPage([300, 400]);
  const group = doc.getForm().createRadioGroup('state');
  states.forEach((_, i) => group.addOptionToPage(`option ${i}`, page, { x: 10 + 40 * i, y: 10 }));
  group.acroField.dict.delete(N('Opt'));
  group.acroField.getWidgets().forEach((widget, i) => {
    const looks = widget.dict.lookup(N('AP'), PDFDict).lookup(N('N'), PDFDict);
    const [on] = looks.keys().filter((key) => key !== N('Off'));
    looks.set(N(states[i]), looks.get(on)!);
    looks.delete(on);
  });
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const drawing = doc.context.register(doc.context.formXObject([], { BBox: [0, 0, 9, 9], StructParent: 3, PieceInfo: { App: { Private: PDFString.of('Privateword') } } } as never));
  page.node.set(N('Resources'), doc.context.obj({ Font: { SD: font.ref, PieceInfo: font.ref }, XObject: { SE: drawing } }));
  const bytes = await save(doc);
  const results = {
    delete: await pdf.deletePages(bytes, [1]), extract: await pdf.extract(bytes, [0]), split: (await pdf.split(bytes, [[0], [1]]))[0],
    merge: await pdf.merge([bytes, bytes]), duplicate: await pdf.duplicatePages(bytes, [0]),
  };
  for (const [how, out] of Object.entries(results)) {
    const back = await PDFDocument.load(out);
    for (const field of back.getForm().getFields()) {
      field.acroField.getWidgets().forEach((widget, i) => {
        const looks = widget.dict.lookup(N('AP'), PDFDict).lookup(N('N'), PDFDict);
        assert.ok(looks.lookup(N(states[i % states.length])), `${states[i % states.length]} after ${how}`);
      });
    }
    const resources = back.getPage(0).node.Resources()!;
    assert.deepEqual(resources.lookup(N('Font'), PDFDict).keys().map(String), ['/SD', '/PieceInfo'], how);
    assert.ok(resources.lookup(N('XObject'), PDFDict).lookup(N('SE')), how);
    for (const state of states) assert.equal((await pdf.fields(await pdf.fillFields(out, { state })))[0].value, state, how);
    if (how !== 'duplicate') assert.deepEqual(await left(out, 'Privateword'), [], how);
  }
});

test('merged fields never end up with the same name', async () => {
  const file = async (names: string[]) => {
    const doc = await PDFDocument.create();
    const page = doc.addPage();
    names.forEach((name, i) => {
      const field = doc.getForm().createTextField(name);
      field.setText(`${name} here`);
      field.addToPage(page, { x: 10, y: 10 + 50 * i });
    });
    return save(doc);
  };
  for (const names of [['name (2)', 'name'], ['name', 'name (2)']]) {
    const merged = await pdf.merge([await file(['name']), await file(names)]);
    const found = Object.fromEntries((await pdf.fields(merged)).map((f) => [f.name, f.value]));
    assert.deepEqual(found, { name: 'name here', 'name (2)': 'name (2) here', 'name (3)': 'name here' });
  }
});

test('a signed field keeps its picture in a new file but is no signature there', async () => {
  const doc = await PDFDocument.load(await tangled());
  const field = doc.getForm().getTextField('own0').acroField.dict;
  field.set(N('FT'), N('Sig'));
  field.set(N('V'), doc.context.obj({ Type: 'Sig', Contents: PDFHexString.of('00') }));
  const out = await PDFDocument.load(await pdf.extract(await save(doc), [0]));
  assert.ok(out.getForm().getFields().every((f) => !(f instanceof PDFSignature)));
  assert.equal(annotations(out).filter((a) => subtype(a) === 'Widget').length, 2);
});

test('a form that a page move of version 3.0.2 broke can be filled again', async () => {
  const doc = await PDFDocument.load(await tangled());
  const [page] = await doc.copyPages(doc, [0]);
  doc.removePage(0);
  doc.insertPage(2, page);
  const broken = await save(doc);
  const out = await pdf.fillFields(broken, { own0: 'SAVED' });
  const saved = await PDFDocument.load(out);
  const values = annotations(saved, 2).filter((a) => subtype(a) === 'Widget').map((a) => (a.lookup(N('Parent'), PDFDict).lookup(N('V')) as PDFHexString | undefined)?.decodeText());
  assert.ok(values.includes('SAVED'), JSON.stringify(values));
});

test('layers, page order and a large outline survive', async () => {
  const doc = await PDFDocument.create();
  for (let i = 0; i < 300; i++) doc.addPage([100 + i, 100]);
  const layer = doc.context.register(doc.context.obj({ Type: 'OCG', Name: PDFString.of('Notes') }));
  doc.catalog.set(N('OCProperties'), doc.context.obj({ OCGs: [layer], D: { OFF: [layer] } }));
  doc.getPages()[5].node.set(N('Resources'), doc.context.obj({ Properties: { L0: layer } }));
  const bytes = await addOutline(await save(doc), Array.from({ length: 300 }, (_, i) => ({ title: `Part ${i}`, page: i })));
  const out = await pdf.extract(bytes, [299, 5]);
  const back = await PDFDocument.load(out);
  assert.deepEqual(back.getPages().map((p) => p.getWidth()), [399, 105]);
  assert.ok(back.catalog.has(N('OCProperties')));
  assert.deepEqual((await outlineOf(out)).map((e) => [e.title, e.page]), [['Part 5', 1], ['Part 299', 0]]);
  const count = (d: PDFDocument): PDFObject | undefined => d.catalog.lookup(N('Outlines'), PDFDict).get(N('Count'));
  assert.equal((count(back) as PDFNumber).asNumber(), 2);
});

test('layers that are switched off stay off in a merged document', async () => {
  const make = async (config: (layers: PDFRef[]) => object) => {
    const doc = await PDFDocument.create();
    const page = doc.addPage([200, 200]);
    const layers = ['Plan', 'Notes'].map((Name) => doc.context.register(doc.context.obj({ Type: 'OCG', Name: PDFString.of(Name) })));
    page.node.normalize();
    page.node.Resources()!.set(N('Properties'), doc.context.obj({ L0: layers[0], L1: layers[1] }));
    doc.catalog.set(N('OCProperties'), doc.context.obj({ OCGs: layers, D: config(layers) as never }));
    return doc.save();
  };
  const plain = await PDFDocument.create();
  plain.addPage([200, 200]);
  const merged = await PDFDocument.load(await pdf.merge([
    await plain.save(), await make(([, notes]) => ({ OFF: [notes] })), await make(([plan]) => ({ BaseState: 'OFF', ON: [plan] })),
  ]));
  const layers = merged.catalog.lookup(N('OCProperties'), PDFDict);
  const off = layers.lookup(N('D'), PDFDict).lookup(N('OFF'), PDFArray).asArray();
  const used = (page: number) => merged.getPage(page).node.Resources()!.lookup(N('Properties'), PDFDict).get(N('L1'));
  assert.equal(layers.lookup(N('OCGs'), PDFArray).size(), 4);
  assert.deepEqual(off, [used(1), used(2)], 'the same layers the pages use');
  assert.equal(layers.lookup(N('D'), PDFDict).has(N('BaseState')), false);
});

test('a layer of a left-out page leaves not even its name, and the others stay on or off as they were', async () => {
  const doc = await PDFDocument.create();
  const [plan, notes, salary] = ['Plan', 'Notes', 'Salary of A. Smith'].map((name) => doc.context.register(doc.context.obj({ Type: 'OCG', Name: PDFString.of(name) })));
  for (const [i, layers] of [[plan, notes], [salary]].entries()) {
    const page = doc.addPage([200 + i, 200]);
    page.node.set(N('Resources'), doc.context.obj({ Properties: Object.fromEntries(layers.map((layer, n) => [`L${n}`, layer])) }));
    page.node.set(N('Contents'), doc.context.register(doc.context.stream(layers.map((_, n) => `/OC /L${n} BDC 0 0 9 9 re f EMC`).join('\n'))));
  }
  const heading = (name: string) => PDFString.of(name);
  doc.catalog.set(N('OCProperties'), doc.context.obj({
    OCGs: [plan, notes, salary],
    D: {
      OFF: [notes, salary], Locked: [salary], RBGroups: [[plan, notes], [salary]],
      Order: [[heading('drawing.pdf'), plan, [notes]], [heading('payroll.pdf'), salary]],
      AS: [{ Event: 'View', Category: ['View'], OCGs: [notes, salary] }],
    },
    Configs: [{ Name: heading('payroll view'), ON: [salary] }],
  }));
  const bytes = await save(doc);
  for (const out of [await pdf.extract(bytes, [0]), await pdf.deletePages(bytes, [1])]) {
    const back = await PDFDocument.load(out);
    const everything = back.context.enumerateIndirectObjects().map(([, object]) => object.toString()).join('\n');
    assert.doesNotMatch(everything, /Salary|payroll/);
    const properties = back.getPage(0).node.Resources()!.lookup(N('Properties'), PDFDict);
    const [on, off] = [properties.get(N('L0')), properties.get(N('L1'))];
    const layers = back.catalog.lookup(N('OCProperties'), PDFDict);
    const config = layers.lookup(N('D'), PDFDict);
    assert.deepEqual(layers.lookup(N('OCGs'), PDFArray).asArray(), [on, off]);
    assert.deepEqual(config.lookup(N('OFF'), PDFArray).asArray(), [off]);
    assert.equal(config.has(N('Locked')), false);
    assert.equal(config.lookup(N('RBGroups'), PDFArray).size(), 1);
    assert.match(config.lookup(N('Order'), PDFArray).toString(), /^\[ \[ \(drawing\.pdf\) \d+ 0 R \[ \d+ 0 R \] \] \]$/);
    assert.equal(config.lookup(N('AS'), PDFArray).lookup(0, PDFDict).lookup(N('OCGs'), PDFArray).size(), 1);
  }
  const only = await PDFDocument.load(await pdf.extract(bytes, [1]));
  assert.match(only.context.enumerateIndirectObjects().map(([, object]) => object.toString()).join('\n'), /Salary/);
});

test('on a duplicated page, ticking a box with an answer of its own never ticks another one', async () => {
  // Two boxes of one field with their answers in /Opt, one box per answer; and a box that is one object with its field.
  const doc = await PDFDocument.create();
  const page = doc.addPage([300, 300]);
  const field = doc.getForm().createCheckBox('terms');
  field.addToPage(page, { x: 20, y: 200 });
  field.addToPage(page, { x: 20, y: 100 });
  for (const [i, widget] of field.acroField.getWidgets().entries()) {
    const looks = widget.dict.lookup(N('AP'), PDFDict).lookup(N('N'), PDFDict);
    const [on] = looks.keys().filter((key) => key !== N('Off'));
    const drawing = looks.get(on)!;
    looks.delete(on);
    looks.set(N(String(i)), drawing);
  }
  field.acroField.dict.set(N('Opt'), doc.context.register(doc.context.obj(['Agree', 'Disagree'].map((t) => PDFString.of(t)))));
  const news = doc.getForm().createCheckBox('news');
  news.addToPage(page, { x: 100, y: 200 });
  const [box] = news.acroField.getWidgets().map((w) => w.dict);
  const [ref] = news.acroField.dict.lookup(N('Kids'), PDFArray).asArray() as PDFRef[];
  const fields = doc.catalog.lookup(N('AcroForm'), PDFDict).lookup(N('Fields'), PDFArray);
  for (const key of ['FT', 'T'].map(N)) box.set(key, news.acroField.dict.get(key)!);
  box.set(N('Opt'), doc.context.obj([PDFString.of('Send news')]));
  box.delete(N('Parent'));
  fields.set(fields.asArray().indexOf(news.acroField.ref), ref);

  const options = (from: PDFDocument, name: string) => from.getForm().getCheckBox(name).acroField.getExportValues()!.map((v) => v.decodeText());
  const states = (from: PDFDocument, name: string) => from.getForm().getCheckBox(name).acroField.getWidgets().map((w) => w.getAppearanceState()?.decodeText());
  const once = await pdf.duplicatePages(await save(doc), [0]);
  for (const [bytes, copies] of [[once, 2], [await pdf.duplicatePages(once, [1]), 3]] as const) {
    const back = await PDFDocument.load(bytes);
    assert.deepEqual(options(back, 'terms'), Array.from({ length: copies }, () => ['Agree', 'Disagree']).flat());
    assert.deepEqual(options(back, 'news'), Array.from({ length: copies }, () => 'Send news'));
    for (const [i, answer] of ['Agree', 'Disagree'].entries()) {
      const ticked = await PDFDocument.load(await pdf.fillFields(bytes, { terms: answer }));
      assert.deepEqual(states(ticked, 'terms'), Array.from({ length: copies }, () => (i ? ['Off', '1'] : ['0', 'Off'])).flat(), answer);
    }
  }
  // Files duplicated by version 3.1.2 and earlier: the list is as short as it was.
  const old = await PDFDocument.load(once);
  old.getForm().getCheckBox('terms').acroField.dict.set(N('Opt'), old.context.obj(['Agree', 'Disagree'].map((t) => PDFString.of(t))));
  const ticked = await PDFDocument.load(await pdf.fillFields(await save(old), { terms: 'Disagree' }));
  assert.deepEqual(states(ticked, 'terms'), ['Off', '1', 'Off', '1']);
});

test('the choices of a list are not made longer by a second box', async () => {
  const doc = await PDFDocument.create();
  const page = doc.addPage([300, 300]);
  const field = doc.getForm().createDropdown('colour');
  field.setOptions(['Red']);
  field.addToPage(page, { x: 20, y: 200, width: 100, height: 20 });
  const out = await PDFDocument.load(await pdf.duplicatePages(await save(doc), [0]));
  assert.deepEqual(out.getForm().getDropdown('colour').getOptions(), ['Red']);
});
