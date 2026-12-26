#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Downloads the distro images that are too big to commit (debian.erofs, 78 MB)
# into App/Web/, verifying each against its pinned SHA-256. Idempotent: a file
# already present with the right hash is kept. Run before `xcodegen generate`
# (CI does, in both jobs) and once on a fresh checkout.
#
#   Scripts/fetch-distros.sh
#
# alpine.erofs (4 MB) stays committed; Scripts/build-web.sh pins it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/App/Web"
# Must match UNKERNEL_TAG in Scripts/build-web.sh.
UNKERNEL_TAG="v0.3.0-261211-8c60aa6"
RELEASE_URL="https://github.com/pithings/unkernel/releases/download/$UNKERNEL_TAG"

# name  size  sha256 (from the release's distros.json)
IMAGES=(
  "debian.erofs 77791232 15c80aff5089bf6cbcd82964bcecafa1bea5086aa526170bcbd4974b947cdf78"
)

sha256() { shasum -a 256 "$1" | awk '{print $1}'; }

mkdir -p "$OUT"
for entry in "${IMAGES[@]}"; do
  read -r name size want <<<"$entry"
  dest="$OUT/$name"
  if [[ -f "$dest" && "$(sha256 "$dest")" == "$want" ]]; then
    echo "$name: present, sha256 ok"
    continue
  fi
  echo "$name: downloading $size bytes ($UNKERNEL_TAG)"
  curl -fSL --retry 5 --retry-delay 3 --retry-all-errors -o "$dest.part" "$RELEASE_URL/$name"
  got="$(sha256 "$dest.part")"
  if [[ "$got" != "$want" ]]; then
    rm -f "$dest.part"
    echo "error: $name: sha256 $got, expected $want" >&2
    exit 1
  fi
  mv "$dest.part" "$dest"
  echo "$name: ok"
done
