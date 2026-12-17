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

- **Live2D and VRM avatars**: `puppet` displays `Live2D` models (`.model3.json`, `.motion3.json`, `.exp3.json`, and the `Hiyori` sample via `CubismCore`) and `VRM` 0.0 and 1.0 `.glb` models with spring physics, auto-blinking, eye saccades, idle breathing, and lip-sync cadence.
- **Interactive desktop overlay**: `puppet` renders a transparent, borderless, always-on-top `SDL3` window with click-through hit-testing, frameless resizing, cursor eye tracking, hover headpat reactions, and adaptive frame pacing (60, 20, or 0 FPS).
- **ACP harness integration**: `puppet` connects to `ACP` v1 and v2 sessions over `NDJSON` to drive avatar emotions, speech cadence, and body motion, with optional read-only permission auto-approval.
- **Embedded WebUI and live configuration**: `puppet` serves an embedded `WebUI` over `HTTP` to switch or upload avatars with hot-reload, preview emotions, and edit `TOML` settings in `~/.config/puppet/config.toml` and `conf.d` drop-ins.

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
