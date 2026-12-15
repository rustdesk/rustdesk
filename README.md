# eRemote

**Remote desktop client by Cortalis** — built on open-source [RustDesk](https://github.com/rustdesk/rustdesk)

<p align="center">
  <img src="res/logo-header.png" alt="Cortalis eRemote"><br>
  <a href="#building-from-source">Build</a> •
  <a href="#docker-build">Docker</a> •
  <a href="#file-structure">Structure</a>
</p>

eRemote is Cortalis's branded remote desktop client. It connects to **eRemote Server Pro**
(RustDesk Server Pro) for MSP-style unattended access and a web console techs can use when
NinjaOne is unavailable.

Website: placeholder (Cortalis domain TBD).

## Features

| Feature | Description |
|---------|-------------|
| Remote Desktop | Full remote control with multi-monitor support |
| File Transfer | Drag-and-drop file transfer between machines |
| Clipboard Sync | Seamless clipboard sharing |
| Audio Support | Remote audio streaming |
| Unattended Access | Service mode for always-on access |
| TCP Tunneling | Port forwarding through secure tunnels |
| Wake-on-LAN | Wake sleeping machines remotely |
| 2FA | Two-factor authentication support |
| Pro address book | Login against eRemote Server Pro API |

## Quick start

### End users / endpoints

1. Install the eRemote client for your platform
2. Configure (or use a build with secrets baked in):
   - **ID Server**: `your-server:21116`
   - **API Server**: `https://your-server` or `http://your-server:21114`
   - **Key**: Server `id_ed25519.pub`
3. Device enrolls into Pro console for technician access

### Technicians (Ninja down)

Open the **eRemote Server Pro** web console → find device by name → Connect.  
Do not rely on Ninja launch scripts for backup remote support.

### MSPs

See [eRemote Server](https://github.com/Celeratec/eremote-server) for Pro deployment,
migration from OSS, and cutover drill docs.

## Building from source

### Prerequisites

- Rust toolchain (latest stable)
- [vcpkg](https://github.com/microsoft/vcpkg) with dependencies
- Flutter SDK (for Flutter builds)

### Install vcpkg dependencies

```bash
# Windows
vcpkg install libvpx:x64-windows-static libyuv:x64-windows-static opus:x64-windows-static aom:x64-windows-static

# Linux/macOS
vcpkg install libvpx libyuv opus aom
```

### Build commands

```bash
git clone --recurse-submodules https://github.com/Celeratec/eRemote.git
cd eRemote

# Desktop (Flutter — recommended)
python3 build.py --flutter --release

# Android
cd flutter && flutter build apk --release
```

Optional build-time env for Pro-locked clients:

- `RENDEZVOUS_SERVER`
- `RS_PUB_KEY`
- `API_SERVER`

## Docker build

```bash
git clone https://github.com/Celeratec/eRemote.git
cd eRemote
git submodule update --init --recursive
docker build -t "eremote-builder" .
docker run --rm -it -v $PWD:/home/user/rustdesk \
  -v eremote-git-cache:/home/user/.cargo/git \
  -v eremote-registry-cache:/home/user/.cargo/registry \
  -e PUID="$(id -u)" -e PGID="$(id -g)" eremote-builder
```

## File structure

| Directory | Description |
|-----------|-------------|
| `libs/hbb_common` | Video codec, config, network, protobuf |
| `libs/scrap` | Screen capture |
| `libs/enigo` | Keyboard/mouse control |
| `libs/clipboard` | Clipboard |
| `src/server` | Audio/clipboard/input/video services |
| `src/client.rs` | Peer connection handling |
| `flutter` | Flutter UI (desktop + mobile) |
| `ninja/` | NinjaOne install/configure/launch scripts |

## Based on RustDesk

Upstream: [rustdesk/rustdesk](https://github.com/rustdesk/rustdesk) (this tree tracks **1.5.5**+).  
Cortalis maintains branding, Pro server defaults, and NinjaOne deployment helpers.

## Related projects

- [eRemote Server](https://github.com/Celeratec/eremote-server) — Pro deploy/ops
- [RustDesk](https://github.com/rustdesk/rustdesk) — upstream client
- [RustDesk Server Pro](https://rustdesk.com/pricing) — licensed server

## License

Same terms as RustDesk. See [LICENCE](LICENCE).

---

**Cortalis** — eRemote remote support  
Website: placeholder
