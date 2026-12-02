/// <reference types="vitest/config" />
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { playwright } from '@vitest/browser-playwright'

const enableWebkit =
  (globalThis as { process?: { env?: Record<string, string | undefined> } }).process?.env
    ?.VITEST_WEBKIT === '1'

const webkitProject = {
  extends: true as const,
  test: {
    name: 'webkit',
    globals: true,
    setupFiles: './src/test/browser-setup.ts',
    include: [
      'src/test/theme-tokens.browser.test.tsx',
      'src/ui/*.browser.test.tsx',
      'src/features/decks/DeckListPage.browser.test.tsx',
      'src/features/cards/DeckDetailPage.browser.test.tsx',
      'src/features/cards/CardEditorPage.browser.test.tsx',
      'src/features/review/reveal.browser.test.tsx',
      'src/features/settings/SettingsPage.browser.test.tsx',
    ],
    browser: {
      enabled: true,
      provider: playwright(),
      headless: true,
      instances: [{ browser: 'webkit' as const, viewport: { width: 1280, height: 800 } }],
    },
  },
}

export default defineConfig({
  plugins: [react()],
  clearScreen: false,
  optimizeDeps: {
    include: ['@tauri-apps/api/core', '@tauri-apps/api/event'],
  },
  server: { port: 5173, strictPort: true },
  test: {
    projects: [
      {
        extends: true,
        test: {
          name: 'unit',
          globals: true,
          environment: 'jsdom',
          setupFiles: './src/test/setup.ts',
          include: ['src/**/*.test.{ts,tsx}'],
          exclude: ['src/**/*.browser.test.tsx', 'node_modules/**'],
        },
      },
      {
        extends: true,
        test: {
          name: 'browser',
          globals: true,
          setupFiles: './src/test/browser-setup.ts',
          include: ['src/**/*.browser.test.tsx'],
          browser: {
            enabled: true,
            provider: playwright(),
            headless: true,
            instances: [{ browser: 'chromium', viewport: { width: 1280, height: 800 } }],
          },
        },
      },
      ...(enableWebkit ? [webkitProject] : []),
    ],
  },
})
