'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { createRequire } = require('node:module');

const root = path.resolve(__dirname, '../..');
const config = require('./project.json');
const command = process.argv[2];
const allowed = ['build', 'audit', 'plan', 'doctor', 'mcp'];

function run(executable, args, cwd = root, env = process.env) {
  const result = spawnSync(executable === 'node' ? process.execPath : executable, args, {
    cwd, env, stdio: 'inherit', shell: false,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) process.exit(result.status || 1);
}

function removeGeneratedMaps(directory) {
  const { parse } = createRequire(require.resolve('bla-agents'))('@babel/parser');
  for (const entry of fs.readdirSync(directory, { withFileTypes: true })) {
    const file = path.join(directory, entry.name);
    if (entry.isDirectory()) removeGeneratedMaps(file);
    else if (entry.isFile() && entry.name.endsWith('.map')) fs.unlinkSync(file);
    else if (entry.isFile() && /\.(?:js|mjs|cjs)$/.test(entry.name)) {
      const source = fs.readFileSync(file, 'utf8');
      const ast = parse(source, { sourceType: 'unambiguous', allowReturnOutsideFunction: true });
      const comments = (ast.comments || []).filter(comment => /^\s*[@#]\s*sourceMappingURL\s*=/.test(comment.value));
      let clean = source;
      for (const comment of comments.sort((a, b) => b.start - a.start)) {
        clean = clean.slice(0, comment.start) + clean.slice(comment.end);
      }
      if (clean !== source) fs.writeFileSync(file, clean);
    }
  }
}

try {
  if (!allowed.includes(command) || process.argv.length !== 3) {
    throw new Error(`Usage: node tools/bla/run.cjs <${allowed.join('|')}>`);
  }
  if (Number(process.versions.node.split('.')[0]) < 24) {
    throw new Error('Use Node.js 24 or newer for the isolated BLA tooling.');
  }
  const cli = path.join(__dirname, 'node_modules/bla-agents/dist/cli.js');
  if (!fs.existsSync(cli)) throw new Error('Install the pinned tooling first: npm --prefix tools/bla ci');
  const installed = JSON.parse(fs.readFileSync(path.join(__dirname, 'node_modules/bla-agents/package.json'), 'utf8'));
  if (installed.version !== '3.6.1') throw new Error('Expected BLA 3.6.1; run npm --prefix tools/bla ci.');
  const bla = (...args) => run('node', [cli, ...args, '--config', path.join(root, '.blarc')]);

  if (command === 'mcp') {
    run('node', [cli, 'mcp']);
  } else if (command === 'doctor') {
    bla('doctor');
  } else if (command === 'build') {
    if (config.mode === 'manual') throw new Error(config.limitation);
    const cwd = path.resolve(root, config.appDirectory);
    const env = { ...process.env, BLA_RELEASE: '1' };
    if (config.mode === 'next') {
      const appRequire = createRequire(path.join(cwd, 'package.json'));
      const nextPackage = appRequire.resolve('next/package.json');
      const major = Number(JSON.parse(fs.readFileSync(nextPackage, 'utf8')).version.split('.')[0]);
      // Keep declared lifecycle steps, but explicitly select Webpack for this
      // opt-in build. BLA does not provide a Turbopack plugin.
      const scripts = JSON.parse(fs.readFileSync(path.join(cwd, 'package.json'), 'utf8')).scripts || {};
      if (scripts.prebuild) run(config.packageManager, ['run', 'prebuild'], cwd, env);
      run('node', [path.join(path.dirname(nextPackage), 'dist/bin/next'), 'build', ...(major >= 16 ? ['--webpack'] : [])], cwd, env);
      if (scripts.postbuild) run(config.packageManager, ['run', 'postbuild'], cwd, env);
    } else {
      run(config.packageManager, ['run', config.buildScript || 'build'], cwd, env);
      if (config.mode === 'node') {
        for (const target of config.targets) {
          if (!fs.existsSync(path.join(root, target))) throw new Error(`Build output is missing: ${target}`);
          const preview = spawnSync(process.execPath, [cli, 'harden', target, '--dry-run', '--json', '--config', path.join(root, '.blarc')], {
            cwd: root, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024,
          });
          if (preview.error) throw preview.error;
          if (preview.status !== 0) throw new Error('BLA discovery failed; inspect the build output with the plan command.');
          const plan = JSON.parse(preview.stdout);
          if (plan.truncated) throw new Error('BLA discovery reached its artifact limit. Split targets in tools/bla/project.json before releasing.');
          bla('harden', target, '--apply');
          // Original source maps would disclose the very sources being shielded.
          // These are generated output only; a normal build recreates them.
          removeGeneratedMaps(path.join(root, target));
        }
      }
    }
    console.log('BLA build finished. Run application smoke tests and measure bundle size before deploying this build.');
  } else {
    if (!config.targets.length) throw new Error(config.limitation);
    for (const target of config.targets) {
      if (!fs.existsSync(path.join(root, target))) throw new Error(`Missing ${target}. Build the application first; source files are never used as a fallback.`);
    }
    for (const target of config.targets) {
      if (command === 'audit') bla('inspect-release', target);
      else bla('harden', target, '--dry-run');
    }
  }
} catch (error) {
  console.error(`BLA: ${error.message}`);
  process.exitCode = 1;
}
