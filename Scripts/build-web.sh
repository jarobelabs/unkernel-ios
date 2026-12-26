#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds the web bundle the app serves to its WKWebView into App/Web/.
#
#   Scripts/build-web.sh
#
# Inputs, all pinned:
#   web/package-lock.json      unkernel (SDK + kernel wasm), @xterm/xterm and its fit,
#                              serialize and web-links addons, esbuild
#   UNKERNEL_TAG / sums below  alpine.erofs + THIRD-PARTY.md from the matching GitHub release
#
# The output is committed (App/Web/, App/Resources/Licenses/), so CI and Xcode
# never need the network or Node. Re-run this only to bump versions, then
# commit the result. Needs Node 20+ and curl.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEB="$ROOT/web"
OUT="$ROOT/App/Web"
LICENSES="$ROOT/App/Resources/Licenses"

# Must match the "unkernel" version in web/package.json.
UNKERNEL_VERSION="0.3.0-261211-8c60aa6"
UNKERNEL_TAG="v$UNKERNEL_VERSION"
UNKERNEL_COMMIT="8c60aa603a3e57e385b2abc7217702faf9a6cf81"
RELEASE_URL="https://github.com/pithings/unkernel/releases/download/$UNKERNEL_TAG"

# SHA-256 of every pinned input that is not covered by package-lock.json's integrity.
ALPINE_SHA256="562fe5903b78ff621cb06ba89c16a07a62eb951fbbad3a2873975a09541c28bc"   # = distros.json
THIRD_PARTY_SHA256="3aaf44e8680f98a5c37918f47397b3b68a5ba426b5ccce21a059b04f7cc1dab4"
DISTROS_SHA256="dfc6d8fa14157817715307b45925764fd30ccd0a7bacc7ececda778d1adf2d01"
# Checked after npm ci, as a second line of defence (the lock already pins it).
KERNEL_SHA256="462be42ae29e3b0797dbb49fd55bf1a092d8b7f31c4dcd781c42038edd52d61b"

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }
verify() {
  local file="$1" want="$2" got
  got="$(sha256 "$file")"
  if [[ "$got" != "$want" ]]; then
    echo "error: $file: sha256 $got, expected $want" >&2
    exit 1
  fi
}

pkg_version="$(node -p "require('$WEB/package.json').dependencies.unkernel")"
if [[ "$pkg_version" != "$UNKERNEL_VERSION" ]]; then
  echo "error: web/package.json pins unkernel $pkg_version, this script $UNKERNEL_VERSION" >&2
  exit 1
fi

echo "==> npm ci"
(cd "$WEB" && npm ci --no-audit --no-fund)

CACHE="$WEB/.cache/$UNKERNEL_TAG"
mkdir -p "$CACHE"
for f in alpine.erofs THIRD-PARTY.md distros.json; do
  if [[ ! -f "$CACHE/$f" ]]; then
    echo "==> download $f ($UNKERNEL_TAG)"
    curl -fsSL --retry 3 -o "$CACHE/$f.part" "$RELEASE_URL/$f"
    mv "$CACHE/$f.part" "$CACHE/$f"
  fi
done
verify "$CACHE/alpine.erofs" "$ALPINE_SHA256"
verify "$CACHE/THIRD-PARTY.md" "$THIRD_PARTY_SHA256"
verify "$CACHE/distros.json" "$DISTROS_SHA256"
KERNEL="$WEB/node_modules/unkernel/dist/unkernel.wasm"
verify "$KERNEL" "$KERNEL_SHA256"

echo "==> bundle"
# Everything in App/Web is regenerated except debian.erofs (78 MB, not in git:
# Scripts/fetch-distros.sh downloads and verifies it).
mkdir -p "$OUT"
find "$OUT" -mindepth 1 ! -name debian.erofs -delete
# ESM so the SDK's new URL("./unkernel.wasm", import.meta.url) still resolves
# next to app.js. No minification of identifiers keeps stack traces readable;
# whitespace is dropped. --legal-comments=linked keeps license headers in app.js.LEGAL.txt.
(cd "$WEB" && ./node_modules/.bin/esbuild src/main.ts \
  --bundle \
  --format=esm \
  --platform=browser \
  --target=es2022,safari17 \
  --minify-whitespace --minify-syntax \
  --legal-comments=linked \
  --charset=utf8 \
  --log-level=warning \
  --outfile="$OUT/app.js")
cp "$WEB/src/index.html" "$OUT/index.html"
cp "$KERNEL" "$OUT/unkernel.wasm"
cp "$CACHE/alpine.erofs" "$OUT/alpine.erofs"

echo "==> distros (Scripts/fetch-distros.sh)"
"$ROOT/Scripts/fetch-distros.sh"

echo "==> licenses"
mkdir -p "$LICENSES"
cp "$WEB/node_modules/unkernel/LICENSE" "$LICENSES/unkernel-LICENSE.txt"
cp "$WEB/node_modules/unkernel/LICENSE-MIT" "$LICENSES/unkernel-LICENSE-MIT.txt"
cp "$WEB/node_modules/@xterm/xterm/LICENSE" "$LICENSES/xterm-LICENSE.txt"
cp "$WEB/node_modules/@xterm/addon-fit/LICENSE" "$LICENSES/xterm-addon-fit-LICENSE.txt"
# @xterm/addon-serialize is MIT ("license" in its package.json) but its npm
# package carries no LICENSE file; it lives in the xterm.js repository, whose
# LICENSE covers it.
{
  echo "@xterm/addon-serialize — MIT, part of the xterm.js repository"
  echo "(https://github.com/xtermjs/xterm.js/tree/master/addons/addon-serialize)."
  echo "The npm package ships no LICENSE file; this is the xterm.js repository's LICENSE:"
  echo
  cat "$WEB/node_modules/@xterm/xterm/LICENSE"
} > "$LICENSES/xterm-addon-serialize-LICENSE.txt"
# @xterm/addon-web-links: its own LICENSE if the package ships one, otherwise
# the xterm.js repository's (as for serialize above).
if [[ -f "$WEB/node_modules/@xterm/addon-web-links/LICENSE" ]]; then
  cp "$WEB/node_modules/@xterm/addon-web-links/LICENSE" "$LICENSES/xterm-addon-web-links-LICENSE.txt"
else
  {
    echo "@xterm/addon-web-links — MIT, part of the xterm.js repository"
    echo "(https://github.com/xtermjs/xterm.js/tree/master/addons/addon-web-links)."
    echo "The npm package ships no LICENSE file; this is the xterm.js repository's LICENSE:"
    echo
    cat "$WEB/node_modules/@xterm/xterm/LICENSE"
  } > "$LICENSES/xterm-addon-web-links-LICENSE.txt"
fi
cp "$CACHE/THIRD-PARTY.md" "$LICENSES/unkernel-THIRD-PARTY.md"
# The app's own license and the GPL-2.0 §3(b) written offer, shown in
# Settings › Acknowledgements; the root files are the source of truth.
cp "$ROOT/LICENSE" "$LICENSES/unkernel-ios-LICENSE.txt"
cp "$ROOT/SOURCE-OFFER.md" "$LICENSES/SOURCE-OFFER.md"

xterm_version="$(node -p "require('$WEB/node_modules/@xterm/xterm/package.json').version")"
fit_version="$(node -p "require('$WEB/node_modules/@xterm/addon-fit/package.json').version")"
serialize_version="$(node -p "require('$WEB/node_modules/@xterm/addon-serialize/package.json').version")"
web_links_version="$(node -p "require('$WEB/node_modules/@xterm/addon-web-links/package.json').version")"
cat > "$OUT/build-info.json" <<JSON
{
  "unkernel": "$UNKERNEL_VERSION",
  "unkernelTag": "$UNKERNEL_TAG",
  "unkernelCommit": "$UNKERNEL_COMMIT",
  "unkernelSource": "https://github.com/pithings/unkernel/tree/$UNKERNEL_COMMIT",
  "unkernelRelease": "https://github.com/pithings/unkernel/releases/tag/$UNKERNEL_TAG",
  "distro": "debian",
  "distroImage": "$(node -p "require('$CACHE/distros.json').distros.find((d) => d.name === 'debian').image")",
  "distros": $(node -e "
    const d = require('$CACHE/distros.json').distros;
    process.stdout.write(JSON.stringify(d.map(({ name, file, size, sha256, image }) => ({ name, file, size, sha256, image }))));
  "),
  "xterm": "$xterm_version",
  "xtermAddonFit": "$fit_version",
  "xtermAddonSerialize": "$serialize_version",
  "xtermAddonWebLinks": "$web_links_version"
}
JSON

# Covers debian.erofs too: CI runs Scripts/fetch-distros.sh before checking this.
(cd "$OUT" && shasum -a 256 $(ls | grep -v '^SHA256SUMS$' | sort) > SHA256SUMS)
echo "==> App/Web"
cat "$OUT/SHA256SUMS"
du -sh "$OUT"

# Package manifests (name, version, source, license per installed package),
# read offline from the images. Needs an fsck.erofs with zstd support (see
# Scripts/build-erofs-utils.sh); without it the committed TSVs stay as they
# are, which the unit tests catch if the images changed.
if [[ -x "$WEB/.cache/erofs-utils/bin/fsck.erofs" ]] \
  || grep -q 'decompressors:.*zstd' <<<"$(fsck.erofs -V 2>&1 || true)"; then
  echo "==> package manifests (Scripts/gen-manifests.sh)"
  bash "$ROOT/Scripts/gen-manifests.sh"
else
  echo "warning: no fsck.erofs with zstd support (Scripts/build-erofs-utils.sh); package manifests not regenerated" >&2
fi
