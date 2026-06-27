#!/usr/bin/env bash
#
# kmscon-pi installer.
#
#   curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash
#
# DEFAULT (recommended): registers the signed apt feed at
# https://packages.serialseb.com so future upgrades are hands-off
# (`apt update && apt upgrade`), then installs kmscon-<variant>.
#
# DIRECT fallback: `--direct` (or KMSCON_DIRECT=1) skips the feed and just
# downloads the single .deb from the latest GitHub Release and installs it.
# Use this on boxes where you don't want to add an apt source.
#
# Override the auto-detected variant with either:
#   KMSCON_VARIANT=pi5 ./install.sh
#   ./install.sh pi5
#
set -euo pipefail

REPO="serialseb/kmscon-pi"
MODEL_FILE="/proc/device-tree/model"

# Apt feed facts (must match scripts/make-apt-repo.sh).
# Served from the root of a dedicated subdomain, so the key is at
# ${FEED_URL}/kmscon-pi.asc and metadata at ${FEED_URL}/dists/...
FEED_URL="https://packages.serialseb.com"
FEED_SUITE="stable"
FEED_COMPONENT="main"
FEED_ARCH="arm64"
KEYRING="/etc/apt/keyrings/kmscon-pi.gpg"
SOURCES_LIST="/etc/apt/sources.list.d/kmscon-pi.list"

# --- parse args: a variant (pi3/pi5) and/or --direct -----------------------
direct="${KMSCON_DIRECT:-0}"
variant="${KMSCON_VARIANT:-}"
for arg in "$@"; do
  case "$arg" in
    --direct) direct=1 ;;
    pi3|pi5)  variant="$arg" ;;
    -h|--help)
      sed -n '2,20p' "$0" | sed 's/^#\{0,1\} \{0,1\}//'
      exit 0 ;;
    *)
      echo "kmscon-pi: unknown argument '$arg' (expected pi3, pi5, or --direct)" >&2
      exit 1 ;;
  esac
done

# --- require root (re-exec via sudo when possible) -------------------------
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    echo "kmscon-pi: not root, re-running under sudo..." >&2
    exec sudo -E bash "$0" "$@"
  fi
  echo "kmscon-pi: must run as root (try: sudo $0)" >&2
  exit 1
fi

# --- pick the variant ------------------------------------------------------
# Priority: arg/$KMSCON_VARIANT > auto-detect from device-tree model.
if [ -z "$variant" ]; then
  if [ -r "$MODEL_FILE" ] && grep -qa "Raspberry Pi 5" "$MODEL_FILE"; then
    variant="pi5"
  else
    variant="pi3"
  fi
fi

case "$variant" in
  pi3|pi5) ;;
  *)
    echo "kmscon-pi: unknown variant '$variant' (expected pi3 or pi5)" >&2
    exit 1 ;;
esac

pkg="kmscon-${variant}"
echo "kmscon-pi: selected variant: $variant"

report() {
  echo
  echo "kmscon-pi: installed variant '$variant'."
  dpkg-query -W -f='kmscon-pi: package=${Package} version=${Version}\n' "$pkg" 2>/dev/null \
    || dpkg -s "$pkg" 2>/dev/null | grep -i '^Version:' \
    || true
}

# ===========================================================================
# DIRECT mode — old behaviour: one-shot .deb from the GitHub release.
# ===========================================================================
if [ "$direct" = "1" ]; then
  asset="${pkg}_arm64.deb"
  url="https://github.com/${REPO}/releases/latest/download/${asset}"

  tmpdeb="$(mktemp --suffix=.deb)"
  trap 'rm -f "$tmpdeb"' EXIT

  echo "kmscon-pi: [direct] downloading $url"
  if ! curl -fsSL -o "$tmpdeb" "$url"; then
    echo "kmscon-pi: download failed for $asset." >&2
    echo "  The release asset may not exist yet (no build published?)." >&2
    echo "  Check: https://github.com/${REPO}/releases/latest" >&2
    exit 1
  fi

  echo "kmscon-pi: [direct] installing $asset ..."
  apt-get install -y "$tmpdeb"
  report
  exit 0
fi

# ===========================================================================
# DEFAULT mode — register the signed apt feed, then install from it.
# ===========================================================================
echo "kmscon-pi: registering signed apt feed $FEED_URL"

# 1) trust key -> dearmored keyring
install -d -m 0755 /etc/apt/keyrings
if ! curl -fsSL "${FEED_URL}/kmscon-pi.asc" | gpg --dearmor -o "$KEYRING"; then
  echo "kmscon-pi: could not fetch/install the trust key from ${FEED_URL}/kmscon-pi.asc" >&2
  echo "  Is the feed up? Try the direct install instead: $0 --direct" >&2
  exit 1
fi
chmod 0644 "$KEYRING"

# 2) apt source
echo "deb [signed-by=${KEYRING} arch=${FEED_ARCH}] ${FEED_URL} ${FEED_SUITE} ${FEED_COMPONENT}" \
  > "$SOURCES_LIST"
echo "kmscon-pi: wrote $SOURCES_LIST"

# 3) update + install
echo "kmscon-pi: apt-get update ..."
if ! apt-get update; then
  echo "kmscon-pi: apt-get update failed — feed unreachable or not signed correctly." >&2
  echo "  You can retry, or use the direct install: $0 --direct" >&2
  exit 1
fi

echo "kmscon-pi: installing $pkg ..."
if ! apt-get install -y "$pkg"; then
  echo "kmscon-pi: 'apt-get install $pkg' failed (no such package in the feed yet?)." >&2
  echo "  Check the feed: ${FEED_URL}/  — or use the direct install: $0 --direct" >&2
  exit 1
fi

report
echo "kmscon-pi: future upgrades are hands-off: 'sudo apt update && sudo apt upgrade'."
