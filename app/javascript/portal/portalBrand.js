export function applyPortalContrast() {
  const tag = document.querySelector('meta[name="portal-brand"]');
  if (!tag) return;
  const root = document.documentElement;
  root.dataset.brandMode = 'static';
  let worker;
  let timer;
  function finish() {
    clearTimeout(timer);
    worker?.terminate();
  }
  try {
    worker = new Worker(new URL('./brand.worker.ts', import.meta.url), {
      type: 'module',
    });
    worker.onmessage = ({ data }) => {
      finish();
      if (
        !tag.isConnected ||
        !['#ffffff', '#000000'].includes(data.ink) ||
        !(data.duration <= 5)
      )
        return;
      root.style.setProperty('--brand-contrast', data.ink);
      root.dataset.brandMode = 'wasm';
    };
    worker.onerror = finish;
    worker.onmessageerror = finish;
    timer = setTimeout(finish, 250);
    worker.postMessage({ abi: tag.dataset.abi, color: tag.content });
  } catch {
    finish();
    root.dataset.brandMode = 'unavailable';
  }
}
