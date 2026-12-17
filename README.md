# puppet

`puppet` is a native `zig` desktop avatar frontend built to display characters for harnesses with `ACP` support. It is, essentially, a zig port of Project AIRI's Live2D and VRM desktop display with built-in ACP v1- and v2- integration for facial and body movements.

`puppet` has a lower memory footprint (~135MB running at 2k window size) compared to Project AIRI.

## Usage

```console
$ zig build fetch-live2d
$ zig build
$ ./zig-out/bin/puppet
    ____  __  ______  ____  ____________
   / __ \/ / / / __ \/ __ \/ ____/_  __/
  / /_/ / / / / /_/ / /_/ / __/   / /   
 / ____/ /_/ / ____/ ____/ /___  / /    
/_/    \____/_/   /_/   /_____/ /_/

Starting puppet v0.0.0...

Using Live2D model at /var/home/somme/src/puppet/assets/live2d/Hiyori/Hiyori.model3.json
Window size 340x450
WebUI launched at http://127.0.0.1:4173
```

## Features

- `Live2D` and `VRM` avatar rendering (`.model3.json`, `.motion3.json`, `.exp3.json`, `Hiyori` via `CubismCore`, and `VRM` 0.0 and 1.0 `.glb` models with spring physics, auto-blinking, eye saccades, idle breathing, and lip-sync cadence)
- Transparent, borderless, always-on-top `SDL3` desktop overlay with click-through hit-testing, frameless resizing, cursor eye tracking, hover headpat reactions, and adaptive frame pacing (60, 20, or 0 FPS)
- `ACP` v1 and v2 session integration over `NDJSON` for avatar expressions, speech cadence, body motion, and optional read-only permission auto-approval
- Embedded `HTTP` `WebUI` for hot-reloaded `Live2D` and `VRM` avatar uploads, emotion previews, and `TOML` configuration (`~/.config/puppet/config.toml` and `conf.d` drop-ins)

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
