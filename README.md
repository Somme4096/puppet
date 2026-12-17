# puppet

`puppet` is a native `zig` desktop avatar frontend built to display characters for harnesses with `ACP` support. 

This application is, essentially, a zig port of [Project Airi](https://github.com/moeru-ai/airi.git)
's Live2D and VRM desktop display with built-in ACP v1 and v2 integration for facial and body movements.

## Features

- Lower memory footprint (~135MB running at 2k window size) compared to Project AIRI.
- `Live2D` and `VRM` avatar rendering with spring physics, auto-blinking, eye tracking, idle breathing, and lip-sync.
- Headpat support ❤️
- `ACP` v1 and v2 session integration for avatar expressions, speech cadence, body motion.
- `WebUI` for hot-reloaded `Live2D` and `VRM` avatar uploads and `~/.config/puppet/config.toml` configuration edits (also editable manually).

## Installation

```bash
# Install with mise
mise use -g github:Somme4096/puppet

# or

# Install prebuilt binary (Linux x86_64/aarch64, macOS arm64/x86_64, or Windows x86_64)
curl -fsSL https://github.com/Somme4096/puppet/releases/latest/download/puppet-linux-x86_64.tar.gz \
  | tar -xz -C ~/.local/bin puppet

# or

# Build from source with Zig (>= 0.17.1)
zig build fetch-live2d
zig build -Doptimize=ReleaseSafe
```

## Usage

```console
$ zig build fetch-live2d # for default `Hiyori` avatar
$ zig build
$ ./zig-out/bin/puppet

    ____  __  ______  ____  ____________
   / __ \/ / / / __ \/ __ \/ ____/_  __/
  / /_/ / / / / /_/ / /_/ / __/   / /   
 / ____/ /_/ / ____/ ____/ /___  / /    
/_/    \____/_/   /_/   /_____/ /_/

Starting puppet v0.20.52...

Using Live2D model at /var/home/somme/src/puppet/assets/live2d/Hiyori/Hiyori.model3.json
Window size 340x450
WebUI launched at http://127.0.0.1:4173

$ nano ~/.config/puppet/config.toml # Optional settings file editing
```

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


## License

MIT
