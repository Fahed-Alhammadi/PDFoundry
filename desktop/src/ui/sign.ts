// Signatures and initials: the saved ones, and the pad for drawing a new one. Both work the same way and are saved
// apart, so the Initials button never offers a full signature.
import { api } from './api.ts';
import type { InkKind } from './api.ts';
import { button, confirm, dialog, h, iconButton, message, toast } from './dom.ts';
import { pictureRgba, placedFromPng, pngUrl, rgbaCanvas, toPng, trim } from './images.ts';
import type { Placed } from './images.ts';
import { cleanSignature } from '../core/signatureImage.ts';
import type { Rgba } from '../core/signatureImage.ts';

const INKS = [
  { name: 'Black', color: '#111318' },
  { name: 'Blue', color: '#1a3fb0' },
];

/**
 * Shows the saved signatures and the pad. With `onUse`, picking or drawing one hands it over for placing;
 * without it (from Settings) the dialog only manages what is saved. Choose Image takes one from a picture instead:
 * a preview with the paper removed, then the same store and placement as a drawn one. Resolves when it is closed.
 */
export async function signatureDialog(onUse?: (signature: Placed) => void, kind: InkKind = 'signature'): Promise<void> {
  const initials = kind === 'initials';
  const thing = initials ? 'initials' : 'signature';
  const list = h('div.signature-list');
  const pad = h('canvas.signature-pad', { width: 1200, height: 420, 'aria-label': initials ? 'Initials pad. Draw your initials here.' : 'Signature pad. Draw your signature here.', tabIndex: 0 });
  const ctx = pad.getContext('2d')!;
  let ink = INKS[0].color;
  let drawn = false;
  const save = h('input', { type: 'checkbox', checked: true, id: 'save-signature' });

  const refresh = async () => {
    const saved = await api.signatures(kind);
    list.replaceChildren();
    if (!saved.length) {
      return void list.append(h('p.hint', initials
        ? (onUse ? 'No saved initials yet. Draw them below.' : 'No saved initials. Draw them below to save them.')
        : (onUse ? 'No saved signatures yet. Draw one below.' : 'No saved signatures. Draw one below to save it.')));
    }
    for (const signature of saved) {
      const use = async () => {
        if (!onUse) return;
        d.close();
        onUse(await placedFromPng(signature.png));
      };
      list.append(
        h('div.signature-item',
          h('button.signature-use', { type: 'button', disabled: !onUse, 'aria-label': initials ? 'Use these initials' : 'Use this signature', onclick: use },
            h('img', { src: pngUrl(signature.png), alt: initials ? 'Saved initials' : 'Saved signature' })),
          iconButton('trash', initials ? 'Delete initials' : 'Delete signature', async () => {
            if (!(await confirm(initials ? 'Delete these initials?' : 'Delete this signature?', 'Documents you already signed keep it.', 'Delete'))) return;
            await api.removeSignature(signature.id, kind);
            await refresh();
          }),
        ),
      );
    }
  };

  // Drawing
  let last: { x: number; y: number } | null = null;
  const at = (e: PointerEvent) => {
    const box = pad.getBoundingClientRect();
    return { x: ((e.clientX - box.left) / box.width) * pad.width, y: ((e.clientY - box.top) / box.height) * pad.height };
  };
  pad.addEventListener('pointerdown', (e) => {
    try { pad.setPointerCapture(e.pointerId); } catch { /* not a live pointer */ }
    last = at(e);
    ctx.fillStyle = ink;
    ctx.beginPath();
    ctx.arc(last.x, last.y, 3, 0, Math.PI * 2);
    ctx.fill();
    drawn = true;
    useButton.disabled = false;
  });
  pad.addEventListener('pointermove', (e) => {
    if (!last) return;
    const p = at(e);
    ctx.strokeStyle = ink;
    ctx.lineWidth = 6;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.beginPath();
    ctx.moveTo(last.x, last.y);
    ctx.lineTo(p.x, p.y);
    ctx.stroke();
    last = p;
  });
  const end = () => (last = null);
  pad.addEventListener('pointerup', end);
  pad.addEventListener('pointercancel', end);

  const clear = () => {
    ctx.clearRect(0, 0, pad.width, pad.height);
    drawn = false;
    useButton.disabled = true;
  };
  const inkButtons = INKS.map((option, i) =>
    h('button.swatch', {
      type: 'button', title: option.name, 'aria-label': `${option.name} ink`, 'aria-pressed': String(i === 0),
      onclick: (e: MouseEvent) => {
        // Ink already on the pad changes colour too, so the choice can be made after drawing.
        ink = option.color;
        ctx.globalCompositeOperation = 'source-in';
        ctx.fillStyle = ink;
        ctx.fillRect(0, 0, pad.width, pad.height);
        ctx.globalCompositeOperation = 'source-over';
        for (const b of inkButtons) b.setAttribute('aria-pressed', String(b === e.currentTarget));
      },
    }, h('span', { class: `ink-${option.name.toLowerCase()}` })),
  );

  const useButton = button(onUse ? `Use ${thing}` : `Save ${thing}`, async () => {
    if (!drawn) return;
    try {
      const trimmed = trim(pad);
      if (!trimmed) return;
      const png = await toPng(trimmed);
      if (!onUse || save.checked) await api.addSignature(png, kind);
      if (onUse) {
        d.close();
        onUse(await placedFromPng(png));
      } else {
        clear();
        await refresh();
        toast(initials ? 'Initials saved.' : 'Signature saved.');
      }
    } catch (e) {
      toast(message(e), true);
    }
  }, 'primary');
  useButton.disabled = true;

  // From a picture: the dialog switches to a preview of the cleaned image, and Back returns to the pad.
  const problem = h('p.sign-error', { role: 'alert', hidden: true });
  const say = (text: string | null) => {
    problem.textContent = text ?? '';
    problem.hidden = !text;
  };
  const chooseImage = button('Choose Image…', async () => {
    say(null);
    let source: Rgba;
    try {
      const picked = await api.pickSignatureImage();
      if (!picked) return;
      source = await pictureRgba(picked.bytes);
    } catch {
      return say('This image could not be opened.');
    }
    showPreview(source);
  });
  chooseImage.setAttribute('aria-label', initials ? 'Choose an image of your initials' : 'Choose an image of your signature');

  const closeButton = button(onUse ? 'Cancel' : 'Done', () => d.close());
  const main = [
    list,
    h('div.pad-wrap', pad, h('span.pad-line')),
    h('div.pad-tools', h('span.hint', 'Ink'), ...inkButtons, h('span.spacer'), chooseImage, button('Clear', clear),
      onUse ? h('label.check', { for: 'save-signature' }, save, 'Save for next time') : null),
    problem,
  ];
  let closed = () => {};
  const done = new Promise<void>((resolve) => (closed = resolve));
  const d = dialog(initials ? 'Initials' : onUse ? 'Sign' : 'Signatures', main, [closeButton, useButton], { wide: true, onClose: () => closed() });
  const actions = d.el.querySelector('.dialog-actions')!;
  const showMain = () => {
    d.body.replaceChildren(...main);
    actions.replaceChildren(closeButton, useButton);
    chooseImage.focus();
  };

  const showPreview = (source: Rgba) => {
    const remove = h('input', { type: 'checkbox', checked: true, id: 'remove-background' });
    const keep = h('input', { type: 'checkbox', checked: true, id: 'save-signature-image' });
    const stage = h('div.signature-preview', { role: 'img', 'aria-label': initials ? 'Preview of the initials from the image' : 'Preview of the signature from the image' });
    const empty = h('p.sign-error', { role: 'alert', hidden: true }, 'No signature found in this image. Turn off Remove background to use it as is.');
    let result: Rgba | null = null;
    const render = () => {
      result = cleanSignature(source, remove.checked);
      stage.replaceChildren(...(result ? [rgbaCanvas(result)] : []));
      empty.hidden = !!result;
      useImage.disabled = !result;
    };
    const useImage = button(onUse ? `Use ${thing}` : `Save ${thing}`, async () => {
      if (!result) return;
      useImage.disabled = true;
      try {
        const png = await toPng(rgbaCanvas(result));
        if (!onUse || keep.checked) await api.addSignature(png, kind);
        if (onUse) {
          d.close();
          onUse(await placedFromPng(png));
        } else {
          showMain();
          await refresh();
          toast(initials ? 'Initials saved.' : 'Signature saved.');
        }
      } catch (e) {
        useImage.disabled = false;
        toast(message(e), true);
      }
    }, 'primary');
    remove.addEventListener('change', render);
    d.body.replaceChildren(
      stage,
      empty,
      h('div.pad-tools',
        h('label.check', { for: 'remove-background' }, remove, 'Remove background'),
        onUse ? h('label.check', { for: 'save-signature-image' }, keep, 'Save for next time') : null),
    );
    actions.replaceChildren(button('Back', showMain), useImage);
    render();
    (result ? useImage : remove).focus();
  };

  await refresh();
  await done;
}
