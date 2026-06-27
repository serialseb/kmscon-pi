# kmscon-pi

[kmscon](https://github.com/kmscon/kmscon) is a KMS/DRM system console — a
userspace terminal that draws straight to the GPU's display controller, no X11
or Wayland required. This repo builds it for **Raspberry Pi arm64** in GitHub
Actions and publishes installable `.deb`s to
[Releases](https://github.com/serialseb/kmscon-pi/releases/latest), so the Pi
never has to compile it locally.

Two variants are built weekly from kmscon upstream `main`:

| Variant | For | Build |
| --- | --- | --- |
| **pi3** | Pi 3 / 1 GB (no usable GPU for text) | software-rendered, size-optimised (`--buildtype=minsize`) |
| **pi5** | Pi 5 | GPU path (`video_drm3d` + `renderer_gltex`) |

License: **MIT** (matches kmscon and its bundled libtsm).

## Install

Easiest — auto-detects your Pi model, registers the signed apt feed (see below),
and installs the right variant so future upgrades are hands-off:

```sh
curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash
```

The two packages **conflict** with each other (`Provides: kmscon`,
`Conflicts: kmscon-pi3, kmscon-pi5`) — install only one per machine.

## Apt feed (recommended)

There's a **GPG-signed apt repository** at **`https://packages.serialseb.com`**,
served from GitHub Pages on a dedicated subdomain (free, auto-deployed by CI on
every build). Register it
once and kmscon upgrades the normal Debian way — `apt update && apt upgrade`.

Easy path (the installer does all of this for you):

```sh
curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash
```

By hand:

```sh
# 1) trust key (armored public key, also committed as kmscon-pi.asc in this repo)
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://packages.serialseb.com/kmscon-pi.asc \
  | sudo gpg --dearmor -o /etc/apt/keyrings/kmscon-pi.gpg

# 2) apt source
echo "deb [signed-by=/etc/apt/keyrings/kmscon-pi.gpg arch=arm64] https://packages.serialseb.com stable main" \
  | sudo tee /etc/apt/sources.list.d/kmscon-pi.list

# 3) install (use kmscon-pi5 on a Pi 5)
sudo apt-get update
sudo apt-get install -y kmscon-pi3
```

## Updating

Once the apt feed is registered, kmscon upgrades like any other Debian package:

```sh
sudo apt update && sudo apt upgrade
```

New builds land in the feed weekly (the `Version:` field carries the build
date), so this pulls them with no extra steps.

### Direct download (no feed)

If you'd rather not add an apt source, use `--direct` (or `KMSCON_DIRECT=1`) to
fetch and install the single `.deb` straight from the latest GitHub Release:

```sh
curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash -s -- --direct
```

Or fully by hand:

```sh
# Pi 3
curl -fsSL -o kmscon-pi3.deb \
  https://github.com/serialseb/kmscon-pi/releases/latest/download/kmscon-pi3_arm64.deb
sudo apt-get install -y ./kmscon-pi3.deb

# Pi 5
curl -fsSL -o kmscon-pi5.deb \
  https://github.com/serialseb/kmscon-pi/releases/latest/download/kmscon-pi5_arm64.deb
sudo apt-get install -y ./kmscon-pi5.deb
```

In direct mode `apt-get install` upgrades the package in place when handed a
newer file, so re-running the command is the update path — but it won't happen
automatically the way the apt feed does.

## What's in the package

- `/usr/bin/kmscon` — the console binary (plus the bundled libtsm `.so` if linked
  dynamically).
- `/usr/share/terminfo/k/kmscon` — kmscon's own terminfo entry, compiled in CI
  (see [Caveats](#caveats)).
- `/etc/kmscon/kmscon.conf` — the shipped console config, installed as a
  **conffile** (your edits survive upgrades).
- `postinst` runs `setcap cap_sys_tty_config+ep /usr/bin/kmscon` so it can drive
  the VT/DRM without running as root, then `ldconfig`.

## Running it

The capability is already set by the package, so a minimal correct launch is:

```sh
TERM=xterm-256color COLORTERM=truecolor \
  /usr/bin/kmscon --vt=1 --no-libseat --term xterm-256color --login
```

- `--no-libseat` uses kmscon's own VT/DRM path (the proven mechanism — see
  Caveats for why libseat is parked).
- `COLORTERM=truecolor` enables 24-bit colour even though the terminfo entry is
  256-colour.

The full console-autostart story (tty1 `.bashrc` launch, hang-proof watchdog,
the `kmscon-cap` two-binary layout) lives in the source recipe over in
[`serialseb/seb.house`](https://github.com/serialseb/seb.house) under
`deb/pi/vt/` — it's intentionally not reproduced here.

## Caveats

Carried over from the on-Pi work (`deb/pi/vt/HANDOVER.md` in seb.house):

- **Font rendering differs.** v10 uses the **freetype** font engine, not v9's
  pango. Same `DejaVu Sans Mono`, but glyph rendering looks different. Known open
  quality gap — it's an engine difference, config can't fix it.
- **libseat / rootless is parked.** The no-cap rootless path hangs on the Pi
  (seatd activation handover from a login shell never completes → black,
  can't-switch-VT lock). So the package ships the `cap_sys_tty_config` path
  instead. A weekly upstream-watcher tracks the fix.
- **Don't disable seatd.** The Pi desktop (lightdm + labwc) needs it. kmscon here
  uses `--no-libseat` and ignores seatd; leave the service enabled.
- **terminfo / colour.** terminfo is fixed in CI so the real `kmscon` entry now
  ships. The config still defaults to `term=xterm-256color` for maximum app
  compatibility, with 24-bit colour via `COLORTERM=truecolor`.

## Build / CI

A weekly [GitHub Actions workflow](.github/workflows/build.yml)
(`cron: '0 6 * * 1'`, plus `workflow_dispatch` for manual runs) builds both
variants on the free **`ubuntu-24.04-arm`** native runner inside a
**`debian:trixie`** container (matching the Pi's glibc), fixes terminfo, packages
the `.deb`s, and publishes a single release containing both assets. No QEMU — the
runner is native arm64.

The build/packaging contract is [`SPEC.md`](SPEC.md). The original on-Pi recipe
this was ported from lives in
[`serialseb/seb.house`](https://github.com/serialseb/seb.house) `deb/pi/vt/`
(`kmscon-build-v10.sh`, `kmscon.conf`, `HANDOVER.md`).

## License

MIT. See [`LICENSE`](LICENSE).
