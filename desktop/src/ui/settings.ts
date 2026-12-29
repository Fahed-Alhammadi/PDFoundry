// Settings and About. Settings follows the system layout: plain rows in unlabelled groups, About in its own last one.
import { api } from './api.ts';
import type { AppInfo, LinkName, Settings, UpdateState } from './api.ts';
import { h, icon, toast } from './dom.ts';
import { signatureDialog } from './sign.ts';

export class SettingsView {
  readonly el = h('section.view.settings', { 'aria-label': 'Settings' });
  private info: AppInfo;
  private showingAbout = false;

  /** Called after the list of recent files was cleared. */
  private readonly cleared: () => unknown;

  /** Changes the appearance, here and in the sidebar, and draws this page again. */
  private readonly setAppearance: (value: Settings['appearance']) => Promise<void>;

  constructor(info: AppInfo, cleared: () => unknown, setAppearance: (value: Settings['appearance']) => Promise<void>) {
    this.info = info;
    this.cleared = cleared;
    this.setAppearance = setAppearance;
  }

  setUpdate(state: UpdateState): void {
    this.info.update = state;
    if (!this.el.hidden) void this.render();
  }

  showAbout(): void {
    this.showingAbout = true;
    this.aboutText = null;
    void this.render();
  }

  /** Counts renders: one that waited for the app side draws nothing if a newer one started meanwhile. */
  private renders = 0;

  async render(): Promise<void> {
    const turn = ++this.renders;
    if (this.showingAbout) return this.renderAbout(turn);
    const [recent, signatures, initials] = await Promise.all([api.recent(), api.signatures(), api.signatures('initials')]);
    // Opening About (or another render) while the lists were on their way: that view stays.
    if (turn !== this.renders) return;
    const appearance = h('div.segmented', { role: 'radiogroup', 'aria-label': 'Appearance' },
      ...(['system', 'light', 'dark'] as const).map((value) =>
        h('button', {
          type: 'button', role: 'radio', 'aria-checked': String(this.info.settings.appearance === value),
          onclick: async () => {
            await this.setAppearance(value);
          },
        }, value === 'system' ? 'System' : value === 'light' ? 'Light' : 'Dark'),
      ),
    );
    const autoUpdate = h('div.segmented', { role: 'radiogroup', 'aria-label': 'Automatic updates' },
      ...([true, false] as const).map((on) =>
        h('button', {
          type: 'button', role: 'radio', 'aria-checked': String(this.info.settings.autoUpdate === on),
          onclick: async () => {
            this.info.settings = await api.setAutoUpdate(on);
            void this.render();
          },
        }, on ? 'On' : 'Off'),
      ),
    );
    this.el.replaceChildren(
      h('header.view-header', h('div', h('h1', 'Settings'))),
      h('div.settings-body',
        h('div.group', row('appearance', 'tile-coal', 'Appearance', null, appearance)),
        h('div.group',
          row('sign', 'tile-ember', 'Signatures', signatures.length === 1 ? '1 saved' : `${signatures.length} saved`, null,
            () => void signatureDialog().then(() => this.render())),
          row('initials', 'tile-ember', 'Initials', initials.length === 1 ? '1 saved' : `${initials.length} saved`, null,
            () => void signatureDialog(undefined, 'initials').then(() => this.render())),
          row('documents', 'tile-coal', 'Recent files', recent.length === 1 ? '1 file on the list' : `${recent.length} files on the list`,
            h('button.button', { type: 'button', disabled: !recent.length, onclick: () => void api.clearRecent().then(() => Promise.all([this.render(), this.cleared()])) }, 'Clear list')),
        ),
        h('p.group-note', 'PDFoundry opens your files where they are and saves changes back to the same file when you choose Save. Clearing the list does not delete any file, and an open document stays open.'),
        h('div.group', this.updateRow(), row('down', 'tile-coal', 'Automatic updates',
          !this.info.settings.autoUpdate ? 'Off. PDFoundry looks for a new version only when you choose Check for updates.'
            : this.info.canUpdate ? 'Looks for a new version once a day and downloads it.' : 'Looks for a new version once a day.', autoUpdate)),
        h('p.group-note', 'Checking for updates is the only time PDFoundry uses the internet. Your documents are never sent anywhere.'),
        h('div.group', row('info', 'tile-coal', 'About PDFoundry', null, null, () => this.showAbout())),
      ),
    );
  }

  private updateRow(): HTMLElement {
    const state = this.info.update;
    let detail = `Version ${this.info.version}`;
    let control: HTMLElement | null = h('button.button', { type: 'button', onclick: () => void api.checkForUpdates() }, 'Check for updates');
    if (state.state === 'checking') {
      detail = 'Checking…';
      (control as HTMLButtonElement).disabled = true;
    } else if (state.state === 'none') detail = `Version ${this.info.version} is the latest.`;
    else if (state.state === 'downloading') {
      detail = `Downloading version ${state.version}${state.percent ? `, ${state.percent}%` : '…'}`;
      control = null;
    } else if (state.state === 'ready') {
      detail = `Version ${state.version} is ready to install.`;
      control = h('button.button.primary', { type: 'button', onclick: () => void api.installUpdate() }, 'Restart to update');
    } else if (state.state === 'available') {
      detail = `Version ${state.version} is available.`;
      control = h('button.button.primary', { type: 'button', onclick: () => void api.open('releases') }, 'Download');
    } else if (state.state === 'error') detail = `Could not check for updates: ${state.message}`;
    return row('update', 'tile-coal', 'Updates', detail, control);
  }

  private aboutText: { title: string; file: string } | null = null;

  /** About PDFoundry, in the shared layout: brand panel, Support, Project, Legal, then the copyright line. */
  private renderAbout(turn: number): void {
    if (this.aboutText) return void this.renderText(this.aboutText, turn);
    const link = (name: string, label: string, target: LinkName) =>
      h('button.row.link', { type: 'button', onclick: () => void api.open(target) },
        h('span.link-icon', icon(name, 20)), h('span.row-text', h('span.row-title', label)), icon('external', 16));
    const page = (name: string, label: string, title: string, file: string, detail?: string) =>
      h('button.row.link', { type: 'button', onclick: () => { this.aboutText = { title, file }; void this.render(); } },
        h('span.link-icon', icon(name, 20)), h('span.row-text', h('span.row-title', label)),
        detail ? h('span.row-value', detail) : null, icon('forward', 16));
    const version = h('button.version', {
      type: 'button', title: 'Copy the version number', 'aria-label': `Version ${this.info.version}, copy`,
      onclick: () => void api.copyText(this.info.version).then(() => toast('Version copied')),
    }, `Version ${this.info.version}`);
    this.el.replaceChildren(
      h('header.view-header', h('div.crumb',
        h('button.button.quiet', { type: 'button', onclick: () => this.showSettings() }, icon('back', 16), 'Settings'), h('h1', 'About PDFoundry'))),
      h('div.settings-body',
        h('div.brand-panel',
          h('img.brand-motif', { src: 'logo.png', alt: '', 'aria-hidden': 'true' }),
          h('img.brand-icon', { src: 'logo.png', alt: 'PDFoundry icon', width: 72, height: 72 }),
          h('h2', 'PDFoundry'),
          version,
          h('p', 'Developed by Fahed Alhammadi'),
        ),
        h('h3.group-title', 'Support'),
        h('div.group', link('help', 'Help and documentation', 'help'), link('feedback', 'Send feedback', 'feedback')),
        h('h3.group-title', 'Project'),
        h('div.group', link('globe', 'Official website', 'website'), link('code', 'Source code', 'source'),
          page('sparkle', "What's new", `What's new in ${this.info.version}`, 'whatsnew.txt')),
        h('h3.group-title', 'Legal'),
        h('div.group', link('shield', 'Privacy policy', 'privacy'),
          page('license', 'Software license', 'Software license', 'LICENSE.txt', 'MIT'),
          page('documents', 'Third-party licenses', 'Third-party licenses', 'third-party-licenses.txt')),
        h('p.about-footer', `© ${new Date().getFullYear()} Fahed Alhammadi`),
      ),
    );
  }

  /** A text shipped with the app (release notes, licenses), readable offline. */
  private async renderText(text: { title: string; file: string }, turn: number): Promise<void> {
    const body = await fetch(`about/${text.file}`).then((r) => (r.ok ? r.text() : ''), () => '');
    if (turn !== this.renders) return;
    this.el.replaceChildren(
      h('header.view-header', h('div.crumb',
        h('button.button.quiet', { type: 'button', onclick: () => { this.aboutText = null; void this.render(); } }, icon('back', 16), 'About'),
        h('h1', text.title))),
      h('div.settings-body', h('pre.about-text', body.trim() || 'This text is missing from this build.')),
    );
  }

  showSettings(): void {
    this.showingAbout = false;
    this.aboutText = null;
    void this.render();
  }
}

/** One settings row: a white symbol on a coloured tile, a title, an optional detail and an optional control. */
function row(symbol: string, tile: string, label: string, detail: string | null, control: HTMLElement | null, onclick?: () => void): HTMLElement {
  const content = [
    h('span.tile', { class: tile }, icon(symbol, 18)),
    h('span.row-text', h('span.row-title', label), detail ? h('span.row-detail', detail) : null),
    control,
    onclick ? icon('forward', 16) : null,
  ];
  return onclick ? h('button.row', { type: 'button', onclick }, ...content) : h('div.row', ...content);
}
