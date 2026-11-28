# BLA integration — mehdiosafii/foorsa-student

[BLA](https://github.com/qybaihe/bla) is installed as isolated, optional release tooling, pinned to `bla-agents@3.6.1` with a committed npm lockfile. Regular builds do not load the package. The project-local Codex MCP entry also pins version 3.6.1.

## Usage

Run from the repository root using Node.js 24 or newer. Install application dependencies with the project's existing package manager separately.

```sh
npm --prefix tools/bla ci --ignore-scripts
npm --prefix tools/bla test
# Automatic release transformation is not configured for this project.
node tools/bla/run.cjs audit
node tools/bla/run.cjs plan
```

`audit` checks release source-map exposure. `plan` calls BLA's dry-run discovery. Both require the explicit artifact paths in `project.json` and fail if a path is missing; neither falls back to source. Neither command proves behavioral equivalence or resistance to reverse engineering. `doctor` checks the installed tool and agent configuration.

## Coverage and release behavior

This is a Flutter mobile application. APK/AAB/IPA signing and native runtime validation need a separate release integration; do not modify signed packages or live data. BLA tooling is available, but automatic protection is not configured.

Artifact paths: `build/web`.

The protected build is opt-in and writes normal build output. Nothing in this change switches the production deployment command. For CI release experiments, install the isolated tooling and invoke `node tools/bla/run.cjs build` after installing application dependencies. Run application tests against that built output, inspect console errors and measure startup performance before using it in a release. To remove protection, run the existing normal build without `BLA_RELEASE=1` and deploy that fresh output. Do not manually post-process hashed web chunks; the bundler integrations preserve their dependency and content-hash processing.

The committed `.blarc` uses a unique public deterministic seed and `stealth` intensity. A seed is not a secret. Prompt directives, honey source maps, self-sealing, cross-file integrity bindings and SQLite traps are disabled. BLA can substantially increase download/parse costs even at this intensity; this integration does not assert a specific protection score. Keep secrets and authorization on the server. BLA is an obfuscation layer, not encryption or access control.

The tooling tests cover a real BLA-transformed module's exports, state, async values and exceptions, the disabled path without installed tooling, and the Next client/server boundary. They do not replace this application's functional tests. The dedicated CI workflow runs those checks without production credentials.

The Codex MCP registration uses `npx` with an exact package version and may download it on first use. Restart/reload the project in Codex to discover the new server. The session performing this integration is not automatically reconfigured. Prefer the explicit commands above over asking an agent to transform the entire source repository.
