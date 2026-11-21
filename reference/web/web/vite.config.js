import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { fileURLToPath } from 'node:url';

export default defineConfig({
  root: fileURLToPath(new URL('.', import.meta.url)),
  plugins: [react()],
  server: { port: 5317, proxy: { '/api': 'http://127.0.0.1:4317' } },
  build: { outDir: 'dist', emptyOutDir: true },
});
