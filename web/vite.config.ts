import { defineConfig } from 'vitest/config';
import preact from '@preact/preset-vite';

// Served from https://<user>.github.io/DayLog/, so every asset path is relative.
export default defineConfig({
  base: './',
  plugins: [preact()],
  build: { outDir: 'dist', sourcemap: false },
  test: {
    environment: 'jsdom',
    env: { TZ: 'America/New_York' },
    include: ['tests/unit/**/*.test.{ts,tsx}'],
    setupFiles: ['tests/unit/setup.ts'],
    coverage: {
      provider: 'v8',
      include: ['src/core/**'],
      reporter: ['text', 'json-summary'],
    },
  },
});
