import { defineConfig, loadEnv } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
import { VitePWA } from 'vite-plugin-pwa';
import { fileURLToPath } from 'node:url';
import { i18nCatalogsPlugin } from './src/i18n/plugin';
import { devLoginPlugin } from './src/dev/devLoginPlugin';

const appRoot = fileURLToPath(new URL('.', import.meta.url));

export default defineConfig(({ command, mode }) => {
  const env = loadEnv(mode, appRoot, '');
  const devLoginEnabled = command === 'serve' && env.VITE_DEV_LOGIN === 'true';

  return {
    plugins: [
      i18nCatalogsPlugin(appRoot),
      react(),
      tailwindcss(),
      ...(devLoginEnabled
        ? [
            devLoginPlugin({
              supabaseUrl: env.VITE_SUPABASE_URL,
              serviceRoleKey: env.SUPABASE_SERVICE_ROLE_KEY,
            }),
          ]
        : []),
      VitePWA({
        registerType: 'autoUpdate',
        strategies: 'injectManifest',
        srcDir: 'src',
        filename: 'sw.ts',
        includeAssets: ['favicon.svg', 'icon-192.png', 'icon-512.png'],
        manifest: {
          name: 'Plateia',
          short_name: 'Plateia',
          description: 'The neighborhood square.',
          theme_color: '#0f766e',
          background_color: '#f7f7f4',
          display: 'standalone',
          start_url: '/deck',
          scope: '/',
          icons: [
            { src: 'icon-192.png', sizes: '192x192', type: 'image/png', purpose: 'any' },
            { src: 'icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'any' },
            { src: 'icon-512.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
            { src: 'favicon.svg', sizes: 'any', type: 'image/svg+xml' },
          ],
        },
        injectManifest: {
          globPatterns: ['**/*.{js,css,html,svg,png,ico,webmanifest,woff2}'],
        },
      }),
    ],
    resolve: {
      alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
    },
    server: {
      port: 5178,
      strictPort: true,
      proxy: { '/api': 'http://localhost:8787' },
    },
  };
});
