# puppet

`puppet` is a native `zig` desktop avatar frontend, built to display characters for `ACP` harnesses.

## Overview

`puppet` runs `AIRI` character modules and connects to `ACP` sessions without bundling a browser runtime, memory store, or embedded inference.
`airi-packages.yaml` catalogs those `AIRI` modules, selection decisions, and `zig` targets.

## Architecture

- `PuppetRuntime` unifies `AppSettings`, `AcpEngine`, `CadenceGenerator`, `MagicLive2dDriver`, `Live2dAvatar`, `VrmAvatar`, and `FramePacer`.
- `LoadedConfigSet` stores merged `TOML` settings loaded from `~/.config/puppet/config.toml` and drop-in files.
- `Live2dAvatar` evaluates emotions, eye tracking, spring physics, and `.model3.json`/`.motion3.json`/`.exp3.json` assets, loading the `Hiyori` sample model, `PNG` textures, and `CubismCore` optionally at runtime via `std.DynLib`.
- `VrmAvatar` parses `VRM` 0.0 and 1.0 `.glb` files, blends expressions, runs `VRMC_springBone` Verlet physics, and computes camera projection and ray-sphere hit-testing.
- `DesktopApp` renders a transparent, borderless, always-on-top `SDL3` window with click-through hit-testing, frameless edge resize, and adaptive `FramePacer` throttling (60, 20, or 0 FPS).
- `ConfigStore` and `ConfigServer` in `src/web/` serve the `HTTP` configuration and control API for `WebUI`.
- `AcpEngine`, `AcpInbox`, and `AcpRunner` consolidate `ACP` v1 and v2 `NDJSON` framing, avatar state mapping, read-only permission auto-approval, and managed subprocess sessions.

## Usage

`puppet` accepts no command-line arguments and loads configuration from `~/.config/puppet/config.toml` for `WebUI` management.

```sh
zig build fetch-live2d
zig build
./zig-out/bin/puppet
```

## Verification

On every commit, `hk` runs hooks from `hk.pkl`.
`hk` runs `zig` to check source files, policy rules, and `prop` tests, and `hk` runs `strict` on `README.md`.
`hk` validates commit messages against Conventional Commits and checks commit messages for disallowed punctuation.

```sh
zig build test
zig build lint
strict check --repo . --deny-warnings README.md
hk check --all
```
