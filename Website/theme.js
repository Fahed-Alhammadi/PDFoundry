// Light or dark: as the device is set, until the visitor chooses. Runs before the page is drawn, so it never flashes.
(() => {
  const root = document.documentElement, dark = matchMedia('(prefers-color-scheme: dark)');
  const saved = () => { try { return localStorage.getItem('theme'); } catch { return null; } };
  const show = (choice) => {
    if (choice === 'light' || choice === 'dark') root.dataset.theme = choice;
    root.dataset.now = root.dataset.theme ?? (dark.matches ? 'dark' : 'light');
    const color = root.dataset.now === 'dark' ? '#12141c' : '#f4f0ea';
    if (root.dataset.theme) document.querySelectorAll('meta[name="theme-color"]').forEach((meta) => { meta.content = color; });
    document.querySelector('.theme')?.setAttribute('aria-label', root.dataset.now === 'dark' ? 'Switch to light mode' : 'Switch to dark mode');
  };
  show(saved());
  dark.addEventListener('change', () => show());
  document.addEventListener('DOMContentLoaded', () => {
    show();
    document.querySelector('.theme')?.addEventListener('click', () => {
      const next = root.dataset.now === 'dark' ? 'light' : 'dark';
      try { localStorage.setItem('theme', next); } catch { /* storage is off: it holds for this page */ }
      show(next);
    });
  });
})();
