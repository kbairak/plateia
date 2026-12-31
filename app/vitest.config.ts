import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';
import { fileURLToPath } from 'node:url';
import { i18nCatalogsPlugin } from './src/i18n/plugin';

// Unit tests run in `node` by default; component tests opt into jsdom with a
// `// @vitest-environment jsdom` docblock at the top of the file.
export default defineConfig({
  plugins: [i18nCatalogsPlugin(fileURLToPath(new URL('.', import.meta.url))), react()],
  resolve: {
    alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
  },
  test: {
    environment: 'node',
    globals: true,
    include: ['src/**/*.test.{ts,tsx}', 'server/**/*.test.ts', 'scripts/**/*.test.mjs'],
    setupFiles: [],
    passWithNoTests: true,
  },
});
