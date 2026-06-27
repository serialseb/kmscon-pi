#!/usr/bin/env bash
# package.sh <pi3|pi5> — turn a staged tree (stage/<variant>/) into a Debian
# package at dist/kmscon-<variant>_arm64.deb (STABLE filename; the version lives
# in the control Version: field). Pure shell, runnable as root in debian:trixie.
#
# Contract (see SPEC.md "Packaging interface"):
#   Package:      kmscon-<variant>
#   Architecture: arm64
#   Version:      ${KMSCON_VERSION}~git${BUILD_DATE}.${KMSCON_SHA}
#   Provides:     kmscon          Conflicts: the other variant (mutually exclusive)
#   conffile:     /etc/kmscon/kmscon.conf
#   postinst:     setcap cap_sys_tty_config+ep /usr/bin/kmscon ; ldconfig
set -euo pipefail

# --- 1. args ----------------------------------------------------------------
VARIANT="${1:-}"
case "$VARIANT" in
  pi3|pi5) ;;
  *) echo "usage: $(basename "$0") <pi3|pi5>" >&2; exit 2 ;;
esac

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$REPO_ROOT/stage/$VARIANT"
TPL="$REPO_ROOT/packaging"
DIST="$REPO_ROOT/dist"
DEB="$DIST/kmscon-${VARIANT}_arm64.deb"

[ -d "$STAGE/usr" ]     || { echo "package.sh: missing $STAGE/usr — run build.sh $VARIANT first" >&2; exit 1; }
[ -f "$STAGE/BUILDINFO" ] || { echo "package.sh: missing $STAGE/BUILDINFO" >&2; exit 1; }
[ -f "$TPL/kmscon.conf" ] || { echo "package.sh: missing $TPL/kmscon.conf" >&2; exit 1; }

# --- 2. build metadata ------------------------------------------------------
# shellcheck source=/dev/null
. "$STAGE/BUILDINFO"
: "${KMSCON_VERSION:?BUILDINFO missing KMSCON_VERSION}"
: "${KMSCON_SHA:?BUILDINFO missing KMSCON_SHA}"
: "${BUILD_DATE:?BUILDINFO missing BUILD_DATE}"

PKG="kmscon-${VARIANT}"
VERSION="${KMSCON_VERSION}~git${BUILD_DATE}.${KMSCON_SHA}"
# Mutually exclusive: each variant conflicts with the *other* one only.
case "$VARIANT" in
  pi3) CONFLICTS="kmscon-pi5" ;;
  pi5) CONFLICTS="kmscon-pi3" ;;
esac

# --- 3. assemble the package root ------------------------------------------
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
chmod 0755 "$ROOT"   # package root dir → world-readable mode in the archive

cp -a "$STAGE/usr" "$ROOT/usr"

# pi3 is the size-optimised (minsize) build → strip in packaging. Best effort.
if [ "$VARIANT" = "pi3" ] && command -v strip >/dev/null 2>&1; then
  [ -f "$ROOT/usr/bin/kmscon" ] && strip --strip-unneeded "$ROOT/usr/bin/kmscon" 2>/dev/null || true
  while IFS= read -r so; do
    strip --strip-unneeded "$so" 2>/dev/null || true
  done < <(find "$ROOT/usr/lib" -name 'libtsm*.so*' -type f 2>/dev/null)
fi

# Shipped console config — a conffile (admin edits are preserved across upgrades).
install -d -m 0755 "$ROOT/etc/kmscon"
install -m 0644 "$TPL/kmscon.conf" "$ROOT/etc/kmscon/kmscon.conf"

# Console autostart machinery (inert until `kmscon-pi enable`):
#   /usr/bin/kmscon-pi          CLI: enable/disable/status
#   /usr/bin/kmscon-pi-launch   sourced launcher: proven kmscon takeover+watchdog
#   /etc/profile.d/zz-kmscon-pi.sh  login-shell hook, gated by the conffile
#   /etc/default/kmscon-pi      the conffile holding the on/off + knobs
install -d -m 0755 "$ROOT/usr/bin"
install -m 0755 "$TPL/usr/bin/kmscon-pi"        "$ROOT/usr/bin/kmscon-pi"
install -m 0755 "$TPL/usr/bin/kmscon-pi-launch" "$ROOT/usr/bin/kmscon-pi-launch"
install -d -m 0755 "$ROOT/etc/profile.d"
install -m 0755 "$TPL/etc/profile.d/zz-kmscon-pi.sh" "$ROOT/etc/profile.d/zz-kmscon-pi.sh"
install -d -m 0755 "$ROOT/etc/default"
install -m 0644 "$TPL/etc/default/kmscon-pi" "$ROOT/etc/default/kmscon-pi"

# --- 4. Depends -------------------------------------------------------------
# Prefer dpkg-shlibdeps (exact, versioned, derived from the actual ELF). It is
# fragile in a minimal env (needs a debian/control and the depended libs known
# to dpkg), so we fall back to a curated literal list per variant.
compute_depends() {
  local literal
  case "$VARIANT" in
    pi3) literal="libc6, libfreetype6, libfontconfig1, libdrm2, libudev1, libxkbcommon0, libseat1, libsystemd0" ;;
    pi5) literal="libc6, libfreetype6, libfontconfig1, libdrm2, libudev1, libxkbcommon0, libseat1, libsystemd0, libgbm1, libegl1, libgles2" ;;
  esac

  command -v dpkg-shlibdeps >/dev/null 2>&1 || { echo "$literal"; return; }
  [ -x "$ROOT/usr/bin/kmscon" ] || { echo "$literal"; return; }

  local wd; wd="$(mktemp -d)"
  mkdir -p "$wd/debian"
  # dpkg-shlibdeps insists on a debian/control with a binary stanza.
  cat > "$wd/debian/control" <<EOF
Source: $PKG
Package: $PKG
Architecture: arm64
EOF
  : > "$wd/debian/substvars"

  # Let it resolve the vendored private libtsm too (-l<dir>), and don't abort on
  # libs lacking dpkg shlibs metadata (our own libtsm).
  local -a libargs=() ldirs=()
  while IFS= read -r so; do
    libargs+=("$so")
    ldirs+=("-l$(dirname "$so")")
  done < <(find "$ROOT/usr/lib" -name 'libtsm*.so*' -type f 2>/dev/null)

  local out=""
  if ( cd "$wd" && dpkg-shlibdeps -O --ignore-missing-info "${ldirs[@]}" \
         "$ROOT/usr/bin/kmscon" "${libargs[@]}" ) >"$wd/out" 2>"$wd/err"; then
    out="$(sed -n 's/^shlibs:Depends=//p' "$wd/out")"
  fi
  rm -rf "$wd"

  if [ -n "$out" ]; then
    echo "$out"
  else
    echo "package.sh: dpkg-shlibdeps produced no deps; using literal list" >&2
    echo "$literal"
  fi
}
DEPENDS="$(compute_depends)"
# kbd provides kbd_mode, used by the launcher/watchdog to un-stick the keyboard
# after a failed VT takeover. Tiny and effectively always present, but make it
# explicit. Appended here so it's added exactly once on either depends path.
DEPENDS="$DEPENDS, kbd"

# --- 5. DEBIAN control dir --------------------------------------------------
install -d -m 0755 "$ROOT/DEBIAN"
INSTALLED_SIZE="$(du -k -s --exclude=DEBIAN "$ROOT" | cut -f1)"

cat > "$ROOT/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Architecture: arm64
Maintainer: Sebastien Lambla <monsterthatland@gmail.com>
Section: utils
Priority: optional
Provides: kmscon
Conflicts: $CONFLICTS
Depends: $DEPENDS
Recommends: libcap2-bin
Installed-Size: $INSTALLED_SIZE
Homepage: https://github.com/serialseb/kmscon-pi
Description: kmscon system console for Raspberry Pi ($VARIANT)
 KMS/DRM-based system console (kmscon) built from upstream main for Raspberry
 Pi arm64, with a bundled libtsm and a precompiled kmscon terminfo entry.
 The $VARIANT variant targets the matching Pi rendering path.
EOF

# conffiles: admin edits to these survive upgrades (the console config and the
# autostart on/off + knobs).
printf '%s\n' \
  "/etc/kmscon/kmscon.conf" \
  "/etc/default/kmscon-pi" > "$ROOT/DEBIAN/conffiles"

install -m 0755 "$TPL/postinst" "$ROOT/DEBIAN/postinst"
install -m 0755 "$TPL/postrm"   "$ROOT/DEBIAN/postrm"

# --- 6. build ---------------------------------------------------------------
install -d -m 0755 "$DIST"
dpkg-deb --build --root-owner-group "$ROOT" "$DEB"

# --- 7. CI-log summary ------------------------------------------------------
echo "=== built: $DEB ==="
dpkg-deb -I "$DEB"
echo "=== contents ==="
dpkg-deb -c "$DEB"
echo "=== $DEB ==="
