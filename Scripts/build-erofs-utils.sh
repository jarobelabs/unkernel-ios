#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Builds fsck.erofs with zstd support into web/.cache/erofs-utils/ (gitignored)
# for Scripts/gen-manifests.sh. The distro images are zstd-compressed, and
# Homebrew's erofs-utils is built without zstd, so it can't read them
# ("Failed to extract filesystem").
#
#   brew install autoconf automake libtool pkgconf zstd
#   Scripts/build-erofs-utils.sh
#
# The source tarball is pinned by SHA-256 (the same one Homebrew's formula uses).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="1.9.4"
SHA256="7d135aa2550326a5acf20f53c518aea5a8900015ce50700044e40f818c31dd80"
URL="https://git.kernel.org/pub/scm/linux/kernel/git/xiang/erofs-utils.git/snapshot/erofs-utils-$VERSION.tar.gz"
PREFIX="$ROOT/web/.cache/erofs-utils"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL --retry 3 -o "$WORK/src.tar.gz" "$URL"
got="$(shasum -a 256 "$WORK/src.tar.gz" | awk '{print $1}')"
if [[ "$got" != "$SHA256" ]]; then
  echo "error: erofs-utils-$VERSION.tar.gz: sha256 $got, expected $SHA256" >&2
  exit 1
fi
tar -xzf "$WORK/src.tar.gz" -C "$WORK"
cd "$WORK/erofs-utils-$VERSION"
./autogen.sh
./configure --prefix="$PREFIX" --with-libzstd --without-selinux --disable-fuse
make -j4
make install
"$PREFIX/bin/fsck.erofs" -V
