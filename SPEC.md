# kmscon-pi — build contract (SPEC)

This file is the coordination contract between the build script, the Debian
packaging, the CI workflow, and the docs. **All four must agree on the
interfaces below.** Source recipe being ported lives outside this repo at
`/home/sudoku/src/serialseb/seb.house/deb/pi/vt/` (`kmscon-build-v10.sh`,
`kmscon.conf`, `HANDOVER.md`) — read those for the *why*; this file is the *what*.

## Goal

Public repo that builds kmscon (from upstream `github.com/kmscon/kmscon` `main`)
for Raspberry Pi arm64, via GitHub Actions, weekly, producing two installable
`.deb` packages published to GitHub Releases. The Pi never compiles locally.

- **pi3** — software rendering, size-optimised (Pi 3, 1 GB, no usable GPU for text).
- **pi5** — GPU path (drm3d + gltex) for Pi 5. (Pi 5 not on hand yet; build anyway.)

License: MIT (matches kmscon + bundled libtsm).

## Repo layout (who owns what)

```
SPEC.md                       # this contract (owner: orchestrator)
README.md                     # docs owner
install.sh                    # docs owner — provisioning installer, auto-picks variant
scripts/build.sh              # build owner — build.sh <pi3|pi5> -> staged tree
scripts/package.sh            # packaging owner — package.sh <pi3|pi5> -> dist/*.deb
packaging/                    # packaging owner — control/postinst templates + shipped conf
  kmscon.conf                 # shipped console config (install to /etc/kmscon/kmscon.conf)
.github/workflows/build.yml   # CI owner
.gitignore                    # any owner may add (stage/, dist/, build/)
```

## Build interface — `scripts/build.sh <variant>`

- `variant` ∈ `pi3` | `pi5` (required positional arg; error otherwise).
- Env (with defaults): `KMSCON_REF=main`, `LIBTSM_TAG=v4.6.0`, `NJOBS=$(nproc)`,
  `STAGEDIR=$PWD/stage/<variant>`, `BUILDROOT=$PWD/build/<variant>`.
- Runs as root in the CI container → call `apt-get` directly when `id -u`==0,
  else `sudo`. Installs its own build-deps.
- Clones kmscon `$KMSCON_REF`, **bumps the stale bundled libtsm wrap** to
  `$LIBTSM_TAG` (`sed` `subprojects/libtsm.wrap`; `rm -rf subprojects/libtsm`;
  `--force-fallback-for=libtsm`, `-Dlibtsm:tests=false`), runs meson with the
  per-variant flag set (below), then `DESTDIR=$STAGEDIR meson install` into
  prefix `/usr` (NOT /usr/local — this is a system package).
- **Fixes terminfo** so kmscon's own `kmscon` terminfo entry compiles and lands
  at `$STAGEDIR/usr/share/terminfo/k/kmscon`. trixie's ncurses (6.5.20250216) is
  too old: `kmscon.ti` uses `ecma+standout`, `ecma+underline`, `vt100+pf1-pf4`
  which it can't resolve. Fix it (newer ncurses/terminfo.src in the container, or
  vendor the 3 building blocks). The build MUST fail if that entry is missing —
  fixing terminfo is the whole point of moving to CI; do not silently skip it.
- The staged tree must be self-contained: the vendored libtsm `.so` (or static
  link) must be present/resolved so the installed `/usr/bin/kmscon` runs with
  only declared `Depends`. `ldd` the binary; surface any unexpected deps.
- Writes `$STAGEDIR/BUILDINFO` with shell-sourceable lines:
  `KMSCON_VERSION=<from kmscon --version or meson>`, `KMSCON_SHA=<short git sha>`,
  `BUILD_DATE=<YYYYMMDD>`, `VARIANT=<pi3|pi5>`, `LIBTSM_TAG=<tag>`.

### meson flags

Common: `-Dwerror=false -Dtests=false -Ddocs=disabled -Dlibtsm:tests=false
-Dlibseat=enabled -Dvideo_drm2d=enabled -Dvideo_fbdev=enabled
-Dfont_freetype=enabled -Dfont_pango=disabled -Dfont_unifont=enabled
--force-fallback-for=libtsm` (plus `-Ddbus=disabled` only if `meson.options`
defines `dbus`).

- **pi3**: `--buildtype=minsize -Dvideo_drm3d=disabled -Drenderer_gltex=disabled`
  (+ strip in packaging). Size is the priority.
- **pi5**: `--buildtype=release -Dvideo_drm3d=enabled -Drenderer_gltex=enabled`
  (add the GLES/EGL/gbm build-deps this pulls in).

## Packaging interface — `scripts/package.sh <variant>`

- Reads `stage/<variant>/` + `stage/<variant>/BUILDINFO`.
- Produces **`dist/kmscon-<variant>_arm64.deb`** — STABLE filename (so
  `releases/latest/download/kmscon-pi3_arm64.deb` resolves). Version goes in the
  control `Version:` field, not the filename.
- Control: `Package: kmscon-<variant>`, `Architecture: arm64`,
  `Version: ${KMSCON_VERSION}~git${BUILD_DATE}.${KMSCON_SHA}`,
  `Provides: kmscon`, `Conflicts: kmscon-pi3, kmscon-pi5` (minus self → mutually
  exclusive across boxes; never both on one machine), `Maintainer: Sebastien
  Lambla <monsterthatland@gmail.com>`, sensible `Depends` (prefer
  `dpkg-shlibdeps`; at minimum the freetype/fontconfig/drm/udev/xkbcommon/seat
  runtime libs; pi5 also the GL/EGL/gbm runtime libs).
- Ships: `/usr/bin/kmscon`, libtsm lib if dynamic, `/usr/share/terminfo/k/kmscon`,
  any `/usr/share/kmscon/*`, and `/etc/kmscon/kmscon.conf` as a **conffile**.
- `postinst`: `setcap cap_sys_tty_config+ep /usr/bin/kmscon` (the proven
  `--no-libseat` VT/DRM path; tolerate setcap absent → warn), then `ldconfig`.
- `prerm`/`postrm`: best-effort, no failures on remove.

## CI interface — `.github/workflows/build.yml`

- Triggers: `schedule` weekly (`cron: '0 6 * * 1'`, Mon 06:00 UTC) +
  `workflow_dispatch`.
- `permissions: contents: write` (to publish releases).
- Build job: `strategy.matrix.variant: [pi3, pi5]`, `runs-on: ubuntu-24.04-arm`,
  `container: debian:trixie`. Steps: install git/ca-certs, checkout,
  `scripts/build.sh $variant`, `scripts/package.sh $variant`, upload
  `dist/*.deb` as an artifact named per variant.
- Release job: `needs: [build]`, runs once, downloads both artifacts, publishes a
  **single** release tagged `weekly-<YYYYMMDD>` containing both
  `kmscon-pi3_arm64.deb` and `kmscon-pi5_arm64.deb` (use `softprops/action-gh-release@v2`).
  The `latest` release pointer must follow it so the install one-liner works.
- Keep it lean; no QEMU (arm64 runner is native). `workflow_dispatch` must be
  usable to trigger the very first build manually.

## Install one-liner (docs/install.sh must match these URLs)

```
https://github.com/serialseb/kmscon-pi/releases/latest/download/kmscon-pi3_arm64.deb
https://github.com/serialseb/kmscon-pi/releases/latest/download/kmscon-pi5_arm64.deb
```

`install.sh` auto-detects via `/proc/device-tree/model` (contains "Raspberry Pi 5"
→ pi5, else pi3), downloads the matching asset, `apt-get install -y ./file.deb`.

## Carry-over caveats for the README (from HANDOVER.md)

- **font**: v10 uses the freetype engine (not v9's pango); same DejaVu Sans Mono
  but glyph rendering differs. Known open quality gap.
- **libseat/rootless**: the no-cap rootless path is parked (seatd activation hang
  on Pi); we ship the `cap_sys_tty_config` path. Don't disable seatd (desktop
  needs it). A weekly upstream-watcher tracks the fix.
- **terminfo/colour**: default `term=xterm-256color`; 24-bit via
  `COLORTERM=truecolor` in the launch env. The kmscon terminfo now ships too.
