# puppet

`puppet` is a native `zig` desktop avatar frontend built to display characters for harnesses with `ACP` support. 

This application is essentially a zig port of [Project Airi](https://github.com/moeru-ai/airi.git)
's Live2D and VRM desktop display with built-in ACP v1- & v2- integration for facial and body movements.

<p align="center">
  <img src="https://github.com/user-attachments/assets/79ceef68-0c32-45c4-a739-d73e631af321" alt="Dashboard screenshot" width="600" />
  <br />
  <sub>fig.1: A puppet instance, with Mayoi Live2D skin by Bilibili@Yuri幽里_official. <br /> For demonstration purposes only. The application does not come with Mayoi or any other third-party skins. </sub>
</p>

## Features

- Lower memory footprint (~135MB running at 2k window size) compared to Project AIRI.
- `Live2D` and `VRM` avatar rendering with spring physics, auto-blinking, eye tracking, idle breathing, and lip-sync.
- Headpat support ❤️
- `ACP` v1 and v2 session integration for avatar expressions, speech cadence, body motion.
- `WebUI` for hot-reloaded `Live2D` and `VRM` avatar uploads and `~/.config/puppet/config.toml` file.

## Installation

```bash
# Install with mise
mise use -g github:Somme4096/puppet

# or

# Install prebuilt binary (Linux x86_64/aarch64, macOS arm64/x86_64)
curl -fsSL https://github.com/Somme4096/puppet/releases/latest/download/puppet-linux-x86_64.tar.gz \
  | tar -xz -C ~/.local/bin puppet

# or

# Build from source with Zig (>= 0.17.1)
zig build fetch-live2d
zig build -Doptimize=ReleaseSafe
```

On Windows, download `.zip` with `windows` in its name from [Releases](https://github.com/Somme4096/puppet/releases) and run following command in Powershell:

```powershell
winget install -e --id RobedPixel.SDL3
```

To install required SDL3 library. After the command is complete, unzip the downloaded `-windows` archive and run the `.exe` inside the unzipped folder.

## Usage

To run on MacOS and Linux, run `puppet`. To run on Windows, double-click `.exe` file obtained from [Releases](https://github.com/Somme4096/puppet/releases.

```console

$ puppet

    ____  __  ______  ____  ____________
   / __ \/ / / / __ \/ __ \/ ____/_  __/
  / /_/ / / / / /_/ / /_/ / __/   / /   
 / ____/ /_/ / ____/ ____/ /___  / /    
/_/    \____/_/   /_/   /_____/ /_/

Starting puppet v0.20.53...

Config: /var/home/somme/.config/puppet/config.toml (1 loaded file(s), bootstrapped=false)
Display: driver=x11, Window size 450x600 at (64, 64), borderless=true, always_on_top=true, click_through=false
CubismCore: loaded v5.1.0 from /var/home/somme/.local/share/puppet/live2d/libLive2DCubismCore.so (bootstrapped=false)
Model requested: Live2D ((built-in default Hiyori))
Model status: outcome=loaded_default_hiyori, textures=2, drawables=129, physics=true, idle_motions=3, expressions=0
Using Live2D model at /var/home/somme/.local/share/puppet/live2d/Hiyori/Hiyori.model3.json
Pacer: active=60fps, idle=20fps, idle_timeout=3.0s, pause_occluded=true
ACP: enabled=true, protocol=auto, running=false, command=(none)
WebUI launched at http://127.0.0.1:4173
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
