#!/usr/bin/env bash
#
# build.sh — build kmscon (github.com/kmscon/kmscon @ main) for a Raspberry Pi
# arm64 variant, into a self-contained staging tree ready for .deb packaging.
#
# This is the CI port of the proven on-Pi recipe (seb.house deb/pi/vt/
# kmscon-build-v10.sh). It is meant to run as ROOT inside a `debian:trixie`
# arm64 container (native arm64 runner, no QEMU) but also works on a normal
# arm64 Debian box (falls back to sudo). See ../SPEC.md for the binding
# contract this script honours.
#
# Three things make this more than a copy of the on-Pi script:
#   1. it installs its own build-deps (and, for pi5, the GL/EGL/gbm stack);
#   2. it installs into a DESTDIR stage under prefix /usr (a system package),
#      not /usr/local;
#   3. it FIXES terminfo so kmscon's own `kmscon` entry actually compiles and
#      ships — the one step that fails on the Pi (trixie ncurses too old).
#
# Usage:  build.sh <pi3|pi5>
#
set -euo pipefail

# --- config / env (SPEC "Build interface" defaults) -----------------------
VARIANT="${1:-}"
KMSCON_REPO="https://github.com/kmscon/kmscon"
KMSCON_REF="${KMSCON_REF:-main}"          # branch/tag; main has the seat-startup fix
LIBTSM_TAG="${LIBTSM_TAG:-v4.6.0}"        # main needs libtsm >=4.6.0; bundled wrap pins stale 4.4.2
NJOBS="${NJOBS:-$(nproc)}"
STAGEDIR="${STAGEDIR:-$PWD/stage/$VARIANT}"
BUILDROOT="${BUILDROOT:-$PWD/build/$VARIANT}"
SRCDIR="$BUILDROOT/kmscon"

# terminfo building blocks are vendored from upstream ncurses' terminfo.src
# (see the "FIX TERMINFO" stage). Pin TERMINFO_SRC_REF to a snapshot tag for a
# fully reproducible build; master is used by default so the authoritative,
# current capability strings are always picked up.
TERMINFO_SRC_REF="${TERMINFO_SRC_REF:-master}"
TERMINFO_SRC_URL="${TERMINFO_SRC_URL:-https://raw.githubusercontent.com/ThomasDickey/ncurses-snapshots/${TERMINFO_SRC_REF}/misc/terminfo.src}"

# --- log helpers (style copied from the on-Pi recipe) ---------------------
log()  { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m   \xe2\x9c\x93 %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31m   \xe2\x9c\x97 %s\033[0m\n' "$*" >&2; exit 1; }

# --- privilege shim: root => apt directly, else sudo ----------------------
if [[ "$(id -u)" -eq 0 ]]; then
  SUDO=""
else
  command -v sudo >/dev/null || die "not root and sudo not found."
  SUDO="sudo"
fi

# --- arg / variant validation ---------------------------------------------
case "$VARIANT" in
  pi3|pi5) ;;
  "") die "missing variant. Usage: $0 <pi3|pi5>" ;;
  *)  die "unknown variant '$VARIANT'. Usage: $0 <pi3|pi5>" ;;
esac

# --- stage 1: build dependencies ------------------------------------------
# Base set mirrors the on-Pi recipe: meson/ninja/gcc, libseat (seat backend),
# freetype+fontconfig (the freetype font engine), drm/udev/xkbcommon/systemd,
# libcap2-bin (setcap is done in packaging, but keep tooling consistent).
# Plus curl/ca-certificates for cloning + fetching terminfo.src, and
# ncurses-bin for `tic`.
log "Stage 1/5: build dependencies ($VARIANT)"
COMMON_DEPS=(
  git curl ca-certificates pkg-config gcc g++ meson ninja-build
  ncurses-bin libcap2-bin
  libxkbcommon-dev libudev-dev libdrm-dev libsystemd-dev
  libseat-dev libfreetype-dev libfontconfig-dev
)
# pi5 turns on video_drm3d + renderer_gltex, which need the GLVND GLES2/EGL
# headers and gbm. On trixie these are: libgles-dev (GLESv2 dev via GLVND),
# libegl-dev (EGL dev via GLVND), libgbm-dev (Mesa gbm). pi3 is software-only
# and needs none of them.
PI5_DEPS=( libgles-dev libegl-dev libgbm-dev )

DEPS=( "${COMMON_DEPS[@]}" )
[[ "$VARIANT" == pi5 ]] && DEPS+=( "${PI5_DEPS[@]}" )

export DEBIAN_FRONTEND=noninteractive
$SUDO apt-get update -qq
$SUDO apt-get install -y --no-install-recommends "${DEPS[@]}"
ok "build dependencies present"

# --- stage 2: fetch kmscon + bump the stale libtsm wrap -------------------
log "Stage 2/5: clone kmscon $KMSCON_REF and pin libtsm wrap -> $LIBTSM_TAG"
rm -rf "$BUILDROOT"                 # clean build (idempotent-ish)
mkdir -p "$BUILDROOT"
git clone --depth 1 --branch "$KMSCON_REF" "$KMSCON_REPO" "$SRCDIR"
cd "$SRCDIR"
KMSCON_SHA="$(git rev-parse --short HEAD)"

# The bundled subprojects/libtsm.wrap pins libtsm v4.4.2, but kmscon main needs
# >=4.6.0 -> meson dies "found 4.4.2 but need >=4.6.0". Repoint the wrap, drop
# any checked-out copy so meson re-clones the right rev, and force the fallback
# so the vendored libtsm is built (never the stale system one).
sed -i "s|^revision = .*|revision = ${LIBTSM_TAG}|" subprojects/libtsm.wrap
rm -rf subprojects/libtsm
ok "libtsm wrap pinned to $LIBTSM_TAG"

# --- stage 3: meson configure + build -------------------------------------
log "Stage 3/5: meson build ($VARIANT)"
# Common flags (SPEC "meson flags"): software drm2d + fbdev video, freetype font
# engine (pango off — the memory win on a small Pi), unifont as built-in glyph
# fallback, libseat enabled, vendored libtsm. -Ddbus is main-only, so guarded.
COMMON_FLAGS=(
  -Dwerror=false -Dtests=false -Ddocs=disabled -Dlibtsm:tests=false
  -Dlibseat=enabled
  -Dvideo_drm2d=enabled -Dvideo_fbdev=enabled
  -Dfont_freetype=enabled -Dfont_pango=disabled -Dfont_unifont=enabled
  --force-fallback-for=libtsm
)
grep -q "'dbus'" meson.options 2>/dev/null && COMMON_FLAGS+=( -Ddbus=disabled )

# Variant divergence: pi3 is size-optimised software-only (no usable GPU for
# text on the VC4); pi5 turns on the GPU path (drm3d + gltex).
if [[ "$VARIANT" == pi3 ]]; then
  VARIANT_FLAGS=( --buildtype=minsize -Dvideo_drm3d=disabled -Drenderer_gltex=disabled )
else
  VARIANT_FLAGS=( --buildtype=release -Dvideo_drm3d=enabled -Drenderer_gltex=enabled )
fi

meson setup "$BUILDROOT/_build" --prefix=/usr \
  "${COMMON_FLAGS[@]}" "${VARIANT_FLAGS[@]}"
ninja -C "$BUILDROOT/_build" -j"$NJOBS"
ok "kmscon built ($KMSCON_SHA, $VARIANT)"

# --- stage 4: install into the staging tree -------------------------------
log "Stage 4/5: install into staging tree ($STAGEDIR)"
rm -rf "$STAGEDIR"
mkdir -p "$STAGEDIR"
DESTDIR="$STAGEDIR" meson install -C "$BUILDROOT/_build" --no-rebuild
ok "installed to $STAGEDIR"

# --- FIX TERMINFO ---------------------------------------------------------
# Approach (b): vendor the building blocks. kmscon ships scripts/terminfo/
# kmscon.ti, whose entry does use=ecma+standout / ecma+underline /
# vt100+pf1-pf4. trixie's ncurses (6.5.20250216) predates those building blocks,
# so `tic` can't resolve them and the kmscon entry never compiles. We fetch the
# authoritative definitions from upstream ncurses' terminfo.src, prepend them to
# kmscon.ti in ONE file, and tic that file: tic resolves `use=` from entries
# defined earlier in the same compile, so it needs nothing from the (too old)
# system database. Chosen over apt-pinning a newer ncurses from sid because that
# perturbs the build container (libtinfo/glibc churn) for a data-only fix; a
# pinned terminfo.src URL is self-contained and deterministic.
log "Fix terminfo: vendor building blocks + tic kmscon entry"
TI_SRC="$SRCDIR/scripts/terminfo/kmscon.ti"
[[ -f "$TI_SRC" ]] || die "kmscon.ti not found at $TI_SRC (upstream layout changed?)"

TI_WORK="$BUILDROOT/terminfo"
mkdir -p "$TI_WORK"
curl -fsSL "$TERMINFO_SRC_URL" -o "$TI_WORK/terminfo.src" \
  || die "failed to fetch terminfo.src from $TERMINFO_SRC_URL"

# Extract a named terminfo entry (header line + tab-indented continuations, up
# to the next blank line) by exact name match against the alias list.
extract_entry() {
  awk -v n="$1" '
    index($0, n) == 1 && (substr($0, length(n)+1, 1) ~ /[|,]/) { f=1 }
    f { print }
    /^[[:space:]]*$/ { if (f) { print ""; f=0 } }
  ' "$TI_WORK/terminfo.src"
}

: > "$TI_WORK/combined.ti"
for blk in "ecma+standout" "ecma+underline" "vt100+pf1-pf4"; do
  out="$(extract_entry "$blk")"
  [[ -n "$out" ]] || die "building block '$blk' not found in terminfo.src (pin a newer TERMINFO_SRC_REF)"
  printf '%s\n' "$out" >> "$TI_WORK/combined.ti"
done
cat "$TI_SRC" >> "$TI_WORK/combined.ti"

# Compile into the stage's terminfo dir (-x = extended caps). tic still consults
# the system DB for any standard blocks (e.g. xterm+256setaf) that DO exist.
tic -x -s -o "$STAGEDIR/usr/share/terminfo" "$TI_WORK/combined.ti"

KMSCON_TI="$STAGEDIR/usr/share/terminfo/k/kmscon"
[[ -f "$KMSCON_TI" ]] || die "terminfo fix FAILED: $KMSCON_TI missing after tic"
ok "kmscon terminfo entry compiled: $KMSCON_TI"

# --- stage 5: BUILDINFO + dependency report -------------------------------
log "Stage 5/5: BUILDINFO + ldd report"

# Locate the installed binary and the vendored libtsm inside the stage.
KMSCON_BIN="$(find "$STAGEDIR" -type f -path '*/bin/kmscon' | head -1 || true)"
[[ -n "$KMSCON_BIN" && -x "$KMSCON_BIN" ]] || die "installed kmscon binary not found under $STAGEDIR"
LIBTSM_SO="$(find "$STAGEDIR" -name 'libtsm*.so*' | head -1 || true)"
STAGE_LIBDIR="${LIBTSM_SO:+$(dirname "$LIBTSM_SO")}"

# kmscon version: prefer the binary (run with the staged libtsm on the search
# path so it resolves), fall back to meson's project version, then a constant.
KMSCON_VERSION="$(
  LD_LIBRARY_PATH="${STAGE_LIBDIR:-}" "$KMSCON_BIN" --version 2>/dev/null \
    | grep -oE 'v?[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true
)"
if [[ -z "$KMSCON_VERSION" ]]; then
  KMSCON_VERSION="$(
    meson introspect "$BUILDROOT/_build" --projectinfo 2>/dev/null \
      | grep -oE '"version"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 \
      | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true
  )"
fi
KMSCON_VERSION="${KMSCON_VERSION:-v10.0.0}"

cat > "$STAGEDIR/BUILDINFO" <<EOF
KMSCON_VERSION=${KMSCON_VERSION}
KMSCON_SHA=${KMSCON_SHA}
BUILD_DATE=$(date +%Y%m%d)
VARIANT=${VARIANT}
LIBTSM_TAG=${LIBTSM_TAG}
EOF
ok "wrote $STAGEDIR/BUILDINFO (version=$KMSCON_VERSION sha=$KMSCON_SHA)"

# Report shared-lib deps so packaging can compute Depends. Same arch as host, so
# ldd is meaningful. We add the staged libdir to the search path so the vendored
# libtsm resolves; if it still shows "not found" that's only the staged libtsm
# (shipped in the same .deb) — report, never fail.
log "ldd $KMSCON_BIN (deps for packaging Depends)"
LD_LIBRARY_PATH="${STAGE_LIBDIR:-}" ldd "$KMSCON_BIN" || true
if [[ -n "$LIBTSM_SO" ]]; then
  ok "vendored libtsm staged: $LIBTSM_SO"
else
  printf '\033[1;33m   ! no libtsm*.so in stage — assuming static link into kmscon\033[0m\n'
fi

log "DONE: $VARIANT staged at $STAGEDIR"
