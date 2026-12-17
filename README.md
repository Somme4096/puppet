# puppet

`puppet` is a native `zig` desktop avatar frontend built to display characters for harnesses with `ACP` support. It is, essentially, a zig port of Project AIRI's Live2D and VRM desktop display with built-in ACP v1- and v2- integration for facial and body movements.

`puppet` has a lower memory footprint (~135MB running at 2k window size) compared to Project AIRI.

## Usage

```sh
zig build fetch-live2d
zig build
./zig-out/bin/puppet
```

## Features

- `Live2dAvatar` evaluates emotions, cursor eye tracking, spring physics, hover headpat triggers, and `.model3.json`, `.motion3.json`, and `.exp3.json` assets, loading `CubismCore` optionally at runtime via `std.DynLib` and falling back to the `Hiyori` sample model.
- `VrmAvatar` parses `VRM` 0.0 and 1.0 `.glb` files, blends expressions, runs `VRMC_springBone` Verlet physics, and computes camera projection and ray-sphere hit-testing.
- `DesktopApp` renders a transparent, borderless, always-on-top `SDL3` overlay window with click-through hit-testing, frameless edge resize, cross-window eye tracking, and adaptive `FramePacer` throttling (60, 20, or 0 FPS).
- `AcpEngine`, `AcpInbox`, and `AcpRunner` consolidate `ACP` v1 and v2 `NDJSON` framing, read-only permission auto-approval, managed subprocess sessions, and avatar motion via `CadenceGenerator` and `MagicLive2dDriver`.
- `ConfigServer`, `ConfigStore`, and `LoadedConfigSet` serve an embedded `HTTP` `WebUI` for configuration and avatar management backed by `~/.config/puppet/config.toml` and drop-in `TOML` files with hot-applied updates.

## Development

```sh
mise install
hk install --mise
zig build test
zig build lint
zig build zwanzig
strict check --repo . --deny-warnings README.md
hk check --all
```
