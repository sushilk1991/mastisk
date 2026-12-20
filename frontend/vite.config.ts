import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { VitePWA } from 'vite-plugin-pwa';
import { resolve } from 'node:path';
import { writeFileSync } from 'node:fs';

// Build output goes into the Python package so the wheel ships it
const outDir = resolve(__dirname, '..', 'src', 'mastisk', 'pwa');

export default defineConfig({
  plugins: [
    react(),
    // emptyOutDir deletes the tracked .gitkeep; without it the checkout is dirty after every
    // build and repo-pull stops fast-forwarding it.
    { name: 'keep-gitkeep', closeBundle: () => writeFileSync(resolve(outDir, '.gitkeep'), '') },
    VitePWA({
      registerType: 'autoUpdate',
      includeAssets: ['favicon.svg'],
      devOptions: { enabled: false },
      manifest: {
        name: 'Mastisk',
        short_name: 'Mastisk',
        description: 'Personal knowledge wiki with 24/7 research agents',
        theme_color: '#1a1a1a',
        background_color: '#fafafa',
        display: 'standalone',
        orientation: 'portrait',
        icons: [
          { src: 'icons/icon-192.png', sizes: '192x192', type: 'image/png' },
          { src: 'icons/icon-512.png', sizes: '512x512', type: 'image/png' },
          { src: 'icons/icon-maskable.png', sizes: '512x512', type: 'image/png', purpose: 'maskable' },
        ],
      },
      workbox: {
        skipWaiting: true,
        clientsClaim: true,
        cleanupOutdatedCaches: true,
        // /api/* navigations (OAuth callback, CSV export, /api/docs) must reach
        // the daemon instead of being answered with the app shell.
        navigateFallbackDenylist: [/^\/api\//],
        // Workbox tests a RegExp against the full href, so match on pathname.
        runtimeCaching: [
          {
            urlPattern: ({ url }) => url.pathname.startsWith('/api/articles/'),
            handler: 'StaleWhileRevalidate',
            options: { cacheName: 'articles' },
          },
          {
            urlPattern: ({ url }) => /^\/api\/(sidebar|digest|feed)$/.test(url.pathname),
            handler: 'NetworkFirst',
            options: { cacheName: 'views', networkTimeoutSeconds: 2 },
          },
          {
            urlPattern: ({ url }) => url.pathname === '/api/graph/compact',
            handler: 'StaleWhileRevalidate',
            options: { cacheName: 'graph' },
          },
        ],
      },
    }),
  ],
  build: {
    outDir,
    emptyOutDir: true,
    rollupOptions: {
      output: {
        // React changes far less often than app code. In its own chunk, a
        // deploy that only touches the shell re-downloads the small entry
        // instead of entry + React.
        manualChunks(id) {
          if (/\/node_modules\/(react|react-dom|scheduler)\//.test(id)) return 'react';
          return undefined;
        },
      },
    },
  },
  server: {
    port: 5173,
    proxy: {
      '/api': { target: 'http://127.0.0.1:5555', changeOrigin: true },
    },
  },
});
