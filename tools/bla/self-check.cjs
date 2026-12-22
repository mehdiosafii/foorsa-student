'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const test = require('node:test');
const { pathToFileURL } = require('node:url');
const { vitePlugin, withBla } = require('./bundler.cjs');

test('ordinary builds do not require the optional tool installation', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bla-disabled-'));
  try {
    fs.copyFileSync(path.join(__dirname, 'bundler.cjs'), path.join(dir, 'bundler.cjs'));
    const result = spawnSync(process.execPath, ['-e', "const b=require('./bundler.cjs');const c={};if(b.vitePlugin()!==false||b.withBla(c)!==c)process.exit(1)"], {
      cwd: dir, env: { ...process.env, BLA_RELEASE: '0' }, encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('protected ES modules preserve exported names, state, async results and exceptions', async () => {
  const before = process.env.BLA_RELEASE;
  process.env.BLA_RELEASE = '1';
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'bla-runtime-'));
  try {
    const source = `
      let count = 0;
      export function total(prices, discount = 0) {
        if (!Array.isArray(prices)) throw new TypeError('Expected prices');
        return Math.round(prices.reduce((a, b) => a + b, 0) * (1 - discount) * 100) / 100;
      }
      export const increment = () => ++count;
      export async function lookup(value) { return { value: await Promise.resolve(value), ok: true }; }
    `;
    const plugin = vitePlugin();
    const transformed = plugin.renderChunk(source, { fileName: 'assets/application.js' }, { format: 'es' });
    assert.ok(transformed && transformed.code !== source, 'Application chunk must actually be transformed');
    fs.writeFileSync(path.join(dir, 'original.mjs'), source);
    fs.writeFileSync(path.join(dir, 'protected.mjs'), transformed.code);
    const original = await import(pathToFileURL(path.join(dir, 'original.mjs')));
    const protectedModule = await import(pathToFileURL(path.join(dir, 'protected.mjs')));
    assert.deepEqual(Object.keys(protectedModule), Object.keys(original));
    for (const prices of [[], [1, 2, 3], [9.99, 10.01]]) {
      assert.equal(protectedModule.total(prices, 0.2), original.total(prices, 0.2));
    }
    assert.equal(protectedModule.total.name, original.total.name);
    assert.throws(() => protectedModule.total(null), { name: 'TypeError', message: 'Expected prices' });
    for (let i = 0; i < 3; i++) assert.equal(protectedModule.increment(), original.increment());
    assert.deepEqual(await protectedModule.lookup('value'), await original.lookup('value'));
  } finally {
    if (before === undefined) delete process.env.BLA_RELEASE; else process.env.BLA_RELEASE = before;
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Next integration preserves an existing webpack hook and limits protection to production clients', () => {
  const before = process.env.BLA_RELEASE;
  process.env.BLA_RELEASE = '1';
  try {
    const config = withBla({ webpack: (value) => ({ ...value, existingHook: true }) });
    for (const context of [{ dev: true, isServer: false }, { dev: false, isServer: true }]) {
      const result = config.webpack({ plugins: [] }, context);
      assert.equal(result.existingHook, true);
      assert.equal(result.plugins.length, 0);
    }
    const client = config.webpack({ plugins: [] }, { dev: false, isServer: false });
    assert.equal(client.existingHook, true);
    assert.equal(client.plugins.length, 1);
  } finally {
    if (before === undefined) delete process.env.BLA_RELEASE; else process.env.BLA_RELEASE = before;
  }
});
