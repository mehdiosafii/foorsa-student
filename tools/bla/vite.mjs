import { createRequire } from 'node:module';

// Keep the CJS helper external to Vite's config bundler. Its lazy dependency
// lookup must remain relative to tools/bla, including inside pnpm workspaces.
const require = createRequire(import.meta.url);
export const { vitePlugin } = require('./bundler.cjs');
