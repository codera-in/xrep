import { defineConfig } from 'vite';
import { resolve } from 'path';

// Content scripts run as classic scripts in the page, so each one must be a single self-contained file.
// The main build splits shared code into import()ed chunks, which Chrome cannot load in a content script.
// Run once per entry: XREP_ENTRY=content, then XREP_ENTRY=interceptor (see the "build" script).
const entry = process.env.XREP_ENTRY ?? 'content';

export default defineConfig({
  // The main build already copied public/; copying again would overwrite the stamped manifest.
  publicDir: false,
  build: {
    outDir: 'dist',
    emptyOutDir: false,
    lib: {
      entry: resolve(__dirname, `src/content/${entry === 'content' ? 'index' : entry}.ts`),
      name: `XRep_${entry}`,
      formats: ['iife'],
      fileName: () => `${entry}.js`,
    },
  },
});
