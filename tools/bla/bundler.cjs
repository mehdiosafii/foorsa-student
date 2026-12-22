'use strict';

const fs = require('node:fs');
const path = require('node:path');

function enabled() {
  return process.env.BLA_RELEASE === '1';
}

function load() {
  if (Number(process.versions.node.split('.')[0]) < 24) {
    throw new Error('BLA protected builds require Node.js 24 or newer.');
  }
  const installed = JSON.parse(fs.readFileSync(path.join(__dirname, 'node_modules/bla-agents/package.json'), 'utf8'));
  if (installed.version !== '3.6.1') throw new Error('Run npm --prefix tools/bla ci to install BLA 3.6.1.');
  return require('bla-agents/bundler');
}

function options() {
  const config = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../../.blarc'), 'utf8'));
  return {
    intensity: config.intensity,
    seed: config.seed,
    honeySourceMap: false,
    failBuildOnError: true,
    // Keep named vendor/runtime chunks and workers out of the initial rollout.
    exclude: /(?:^|\/)(?:vendor[^/]*|framework-[^/]*|webpack-[^/]*|polyfills-[^/]*|main(?:-app)?-[^/]*)\.js$|(?:^|\/)[^/]*worker[^/]*\.m?js$/i,
  };
}

function vitePlugin() {
  if (!enabled()) return false;
  return { ...load().blaVitePlugin(options()), apply: 'build' };
}

function withBla(config) {
  if (!enabled()) return config;
  if (typeof config === 'function') {
    return async (...args) => withBla(await config(...args));
  }
  if (config && typeof config.then === 'function') return config.then(withBla);
  const { BlaWebpackPlugin } = load();
  const previous = config.webpack;
  return {
    ...config,
    webpack(webpackConfig, context) {
      const result = previous ? previous.call(this, webpackConfig, context) : webpackConfig;
      if (!context.dev && !context.isServer) {
        result.plugins = [...(result.plugins || []), new BlaWebpackPlugin({
          ...options(),
          // Next's numbered shared chunks mix framework and application code.
          // Start with route chunks so React's runtime and shared dependencies
          // do not acquire per-function BLA overhead.
          include: /^static\/chunks\/(?:app|pages)\/.*\.js$/,
        })];
      }
      return result;
    },
  };
}

module.exports = { vitePlugin, withBla };
