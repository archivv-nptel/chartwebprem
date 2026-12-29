import { contrast, type ThemeRequest } from './brandContrast';

self.onmessage = ({ data }: MessageEvent<ThemeRequest>) => {
  const start = performance.now();
  const ink = contrast(data);
  self.postMessage({ ink, duration: performance.now() - start });
};
