#!/usr/bin/env bash
#
# make-apt-repo.sh — build a signed, flat-by-pool apt repository for the kmscon
# Pi .debs, ready to publish to GitHub Pages.
#
#   make-apt-repo.sh <debs_dir> <out_dir>
#
# Produces under <out_dir>:
#   pool/main/<each .deb>
#   dists/stable/main/binary-arm64/Packages{,.gz}
#   dists/stable/{Release,InRelease,Release.gpg}   (GPG-signed)
#   kmscon-pi.asc                                  (armored public trust key)
#   index.html                                     (plain landing page)
#
# The signing key is expected to already be imported into the default GPG
# keyring (CI does `gpg --import`). If $GPG_KEY_ID is set it is passed as
# --default-key so the right key is selected unambiguously.
#
# See SPEC.md and README.md for the apt source line clients end up with.
set -euo pipefail

# --- feed metadata (must match install.sh / README.md) ---------------------
ORIGIN="kmscon-pi"
LABEL="kmscon-pi"
SUITE="stable"
CODENAME="stable"
COMPONENT="main"
ARCH="arm64"
# Feed is served from the root of a dedicated subdomain (GitHub Pages custom
# domain), so paths are https://packages.serialseb.com/{dists,pool,kmscon-pi.asc}.
BASE_URL="https://packages.serialseb.com"
PAGES_DOMAIN="packages.serialseb.com"
GH_REPO="https://github.com/serialseb/kmscon-pi"

usage() {
  echo "usage: $0 <debs_dir> <out_dir>" >&2
  exit 2
}

[ "$#" -eq 2 ] || usage
DEBS_DIR="$1"
OUT_DIR="$2"

# Resolve the repo root from this script's location so kmscon-pi.asc is found
# regardless of the caller's CWD.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PUBKEY_SRC="$REPO_ROOT/kmscon-pi.asc"

# --- sanity checks ---------------------------------------------------------
[ -d "$DEBS_DIR" ] || { echo "make-apt-repo: debs dir not found: $DEBS_DIR" >&2; exit 1; }
shopt -s nullglob
debs=("$DEBS_DIR"/*.deb)
shopt -u nullglob
[ "${#debs[@]}" -gt 0 ] || { echo "make-apt-repo: no .deb files in $DEBS_DIR" >&2; exit 1; }
[ -f "$PUBKEY_SRC" ] || { echo "make-apt-repo: missing trust key: $PUBKEY_SRC" >&2; exit 1; }

# --- install tooling if missing (only attempt when root) -------------------
need_tools() { ! command -v apt-ftparchive >/dev/null 2>&1 || ! command -v gpg >/dev/null 2>&1 || ! command -v gzip >/dev/null 2>&1; }
if need_tools; then
  if [ "$(id -u)" -eq 0 ]; then
    echo "make-apt-repo: installing apt-utils gnupg gzip ..."
    apt-get update
    apt-get install -y --no-install-recommends apt-utils gnupg gzip
  else
    echo "make-apt-repo: missing one of apt-ftparchive/gpg/gzip and not root to install them" >&2
    exit 1
  fi
fi

# --- lay out the tree ------------------------------------------------------
echo "make-apt-repo: building repo in $OUT_DIR"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/pool/main" "$OUT_DIR/dists/$SUITE/$COMPONENT/binary-$ARCH"

for d in "${debs[@]}"; do
  cp -v "$d" "$OUT_DIR/pool/main/"
done

# Everything below is generated with paths relative to the repo root, so run
# apt-ftparchive from inside $OUT_DIR. That makes the Packages `Filename:`
# fields come out as `pool/main/...` — exactly what apt expects under the feed
# base URL.
ABS_OUT="$(cd "$OUT_DIR" && pwd)"
cd "$ABS_OUT"

PKG_REL="dists/$SUITE/$COMPONENT/binary-$ARCH/Packages"

echo "make-apt-repo: scanning pool -> $PKG_REL"
apt-ftparchive packages pool/main > "$PKG_REL"
gzip -9 -k -f "$PKG_REL"   # -> Packages.gz alongside Packages

# --- Release (with checksums over the Packages files) ----------------------
# apt-ftparchive computes the MD5Sum/SHA256 blocks; the metadata fields come
# from -o options. It walks $SUITE's binary-* dirs relative to its argument.
DATE_RFC="$(date -u '+%a, %d %b %Y %H:%M:%S +0000')"
apt-ftparchive release "dists/$SUITE" \
  -o "APT::FTPArchive::Release::Origin=$ORIGIN" \
  -o "APT::FTPArchive::Release::Label=$LABEL" \
  -o "APT::FTPArchive::Release::Suite=$SUITE" \
  -o "APT::FTPArchive::Release::Codename=$CODENAME" \
  -o "APT::FTPArchive::Release::Components=$COMPONENT" \
  -o "APT::FTPArchive::Release::Architectures=$ARCH" \
  -o "APT::FTPArchive::Release::Date=$DATE_RFC" \
  > "dists/$SUITE/Release"

# --- sign the Release ------------------------------------------------------
gpg_args=(--batch --yes)
if [ -n "${GPG_KEY_ID:-}" ]; then
  gpg_args+=(--default-key "$GPG_KEY_ID")
fi

echo "make-apt-repo: signing Release (InRelease + Release.gpg)"
gpg "${gpg_args[@]}" --clearsign -o "dists/$SUITE/InRelease" "dists/$SUITE/Release"
gpg "${gpg_args[@]}" -abs       -o "dists/$SUITE/Release.gpg" "dists/$SUITE/Release"

# --- publish the trust key + landing page ----------------------------------
cp -v "$PUBKEY_SRC" "$ABS_OUT/kmscon-pi.asc"

# CNAME keeps the custom domain bound on every Actions Pages deploy (otherwise
# the deploy resets Pages back to the *.github.io default). Exact host, no more.
printf '%s\n' "$PAGES_DOMAIN" > "$ABS_OUT/CNAME"
echo "make-apt-repo: wrote CNAME ($PAGES_DOMAIN)"

cat > "$ABS_OUT/index.html" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>kmscon-pi apt feed</title>
<style>
  body { font-family: system-ui, sans-serif; max-width: 42rem; margin: 2rem auto; padding: 0 1rem; line-height: 1.5; }
  code, pre { background: #f4f4f4; }
  pre { padding: 1rem; overflow-x: auto; border-radius: 6px; }
  h1 { margin-bottom: 0.2rem; }
</style>
</head>
<body>
<h1>kmscon-pi apt feed</h1>
<p>Signed APT repository of <a href="https://github.com/kmscon/kmscon">kmscon</a>
builds for Raspberry Pi (arm64). Register it once and upgrade kmscon the normal
Debian way with <code>apt update &amp;&amp; apt upgrade</code>.</p>

<h2>One-time setup</h2>
<pre>sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL ${BASE_URL}/kmscon-pi.asc | sudo gpg --dearmor -o /etc/apt/keyrings/kmscon-pi.gpg
echo "deb [signed-by=/etc/apt/keyrings/kmscon-pi.gpg arch=${ARCH}] ${BASE_URL} ${SUITE} ${COMPONENT}" \
  | sudo tee /etc/apt/sources.list.d/kmscon-pi.list
sudo apt-get update
sudo apt-get install kmscon-pi3   # or kmscon-pi5 on a Pi 5</pre>

<p>Or just run the installer (auto-detects your Pi and registers this feed):</p>
<pre>curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash</pre>

<h2>Details</h2>
<ul>
  <li>Trust key: <a href="${BASE_URL}/kmscon-pi.asc">kmscon-pi.asc</a> (GPG, armored)</li>
  <li>Suite <code>${SUITE}</code>, component <code>${COMPONENT}</code>, architecture <code>${ARCH}</code></li>
  <li>Source repo &amp; build CI: <a href="${GH_REPO}">${GH_REPO}</a></li>
  <li>Direct <code>.deb</code> downloads: <a href="${GH_REPO}/releases/latest">latest release</a></li>
</ul>
</body>
</html>
HTML

# --- summary for CI logs ---------------------------------------------------
echo
echo "===== make-apt-repo: tree ====="
if command -v find >/dev/null 2>&1; then
  find . -type f | sort | sed 's/^/  /'
fi
echo
echo "===== make-apt-repo: $PKG_REL ====="
cat "$PKG_REL"
echo
echo "===== make-apt-repo: dists/$SUITE/Release ====="
cat "dists/$SUITE/Release"
echo
echo "make-apt-repo: done. Apt source line:"
echo "  deb [signed-by=/etc/apt/keyrings/kmscon-pi.gpg arch=$ARCH] $BASE_URL $SUITE $COMPONENT"
