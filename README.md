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
- `ACP` v1 and v2 session integration over `stdio`, Streamable `HTTP` + `SSE`, and `WebSocket` for avatar expressions, speech cadence, audio playback, and body motion.
- `TTS` synthesis (`openai`, `elevenlabs`, `azure`, `google`, `voicevox`, `fish_audio`, `cartesia`) with configurable text segmentation and audio-driven formant lip-sync.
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

```console

$ puppet

    ____  __  ______  ____  ____________
   / __ \/ / / / __ \/ __ \/ ____/_  __/
  / /_/ / / / / /_/ / /_/ / __/   / /   
 / ____/ /_/ / ____/ ____/ /___  / /    
/_/    \____/_/   /_/   /_____/ /_/

Starting puppet v0.20.54...

Config: /var/home/somme/.config/puppet/config.toml (1 loaded file(s), bootstrapped=false)
Display: driver=x11, Window size 450x600 at (64, 64), borderless=true, always_on_top=true, click_through=false
CubismCore: loaded v5.1.0 from /var/home/somme/.local/share/puppet/live2d/libLive2DCubismCore.so (bootstrapped=false)
Model requested: Live2D ((built-in default Hiyori))
Model status: outcome=loaded_default_hiyori, textures=2, drawables=129, physics=true, idle_motions=3, expressions=0
Using Live2D model at /var/home/somme/.local/share/puppet/live2d/Hiyori/Hiyori.model3.json
Pacer: active=60fps, idle=20fps, idle_timeout=3.0s, pause_occluded=true
ACP: enabled=true, transport=stdio, protocol=auto, running=false, command=(none)
TTS: enabled=false, protocol=openai, voice=alloy, url=https://api.openai.com/v1
WebUI launched at http://127.0.0.1:4173
```

To run on Windows, double-click the `.exe` file you obtained from [Releases](https://github.com/Somme4096/puppet/releases).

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
