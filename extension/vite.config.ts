import { defineConfig, type Plugin } from 'vite';
import { resolve } from 'path';
import { readFileSync, writeFileSync } from 'fs';

/**
 * Stamps dist/manifest.json with the build time as `version_name`, e.g. "1.0.0 · build 12-13 12:31".
 * Chrome shows version_name on chrome://extensions and the popup header reads it, so a stale
 * (not reloaded) extension is easy to spot.
 */
function stampBuildVersion(): Plugin {
  return {
    name: 'xrep-stamp-build-version',
    apply: 'build',
    closeBundle() {
      const path = resolve(__dirname, 'dist/manifest.json');
      const manifest = JSON.parse(readFileSync(path, 'utf8')) as { version: string; version_name?: string };
      const now = new Date();
      const pad = (n: number): string => String(n).padStart(2, '0');
      const stamp = `${pad(now.getMonth() + 1)}-${pad(now.getDate())} ${pad(now.getHours())}:${pad(now.getMinutes())}`;
      manifest.version_name = `${manifest.version} · build ${stamp}`;
      writeFileSync(path, `${JSON.stringify(manifest, null, 2)}\n`);
    },
  };
}

export default defineConfig({
  publicDir: 'public',
  plugins: [stampBuildVersion()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    rollupOptions: {
      input: {
        // content and interceptor are built separately by vite.content.config.ts (self-contained IIFE files).
        background: resolve(__dirname, 'src/background/index.ts'),
        popup: resolve(__dirname, 'src/popup/popup.html'),
        options: resolve(__dirname, 'src/options/options.html'),
      },
      output: {
        entryFileNames: (chunkInfo) => {
          if (chunkInfo.name === 'background' || chunkInfo.name === 'content' || chunkInfo.name === 'interceptor') {
            return '[name].js';
          }
          return 'assets/[name]-[hash].js';
        },
        chunkFileNames: 'assets/[name]-[hash].js',
        assetFileNames: 'assets/[name]-[hash].[ext]',
      },
    },
  },
});
