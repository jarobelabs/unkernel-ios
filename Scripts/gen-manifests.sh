#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Writes the installed-package manifest of every bundled distro image, read
# offline from the EROFS image itself (the VM is never booted):
#
#   App/Resources/Licenses/debian-13-packages.tsv
#   App/Resources/Licenses/alpine-3.24-packages.tsv
#
#   Scripts/gen-manifests.sh            # both images, from App/Web/
#
# Needs erofs-utils (`brew install erofs-utils`): `fsck.erofs --extract` into a
# temporary directory, else `dump.erofs --cat` (which can't follow symlinks, so
# a "MISSING" copyright in that mode should be rechecked with fsck.erofs). Needs python3 (stdlib only). Run Scripts/fetch-distros.sh first so
# debian.erofs is present. Scripts/build-web.sh runs this at the end when
# erofs-utils is installed. Commit the TSVs it writes.
#
# Each TSV starts with "# key: value" lines (image, file, sha256 from
# App/Web/build-info.json, generated date), then a header row and one row per
# installed package, sorted by name:
#
#   name  version  source  source_version  license  source_url
#
# Debian: from var/lib/dpkg/status; license = the DEP-5 "License:" fields of
# usr/share/doc/<pkg>/copyright (deduplicated), or "unknown (see copyright)"
# for a non-DEP-5 file; source_url = snapshot.debian.org and sources.debian.org
# for the exact source version. Alpine: from lib/apk/db/installed (P, V, L, o,
# c); source_url = the aports tree at the package's commit.
#
# A Debian package with no copyright file in the image is an error (GPL-2.0 §1
# requires the license to ship with the binaries): the rows are still written,
# marked "MISSING", and the script exits 3. Set ALLOW_MISSING_COPYRIGHT=1 to
# exit 0 anyway (only to inspect the output; don't commit it as compliant).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WEB="$ROOT/App/Web"
OUT="$ROOT/App/Resources/Licenses"

# Prefer extracting: the extracted tree lets resolve() follow symlinks (many
# Debian /usr/share/doc/<pkg> entries are symlinks to another package's doc
# directory, and /lib is /usr/lib), which `dump.erofs --cat` does not, so --cat
# would misreport those packages' copyright files as missing.
mode=""
if command -v fsck.erofs >/dev/null 2>&1; then
  mode="extract"
elif command -v dump.erofs >/dev/null 2>&1 && dump.erofs --help 2>&1 | grep -q -- '--cat'; then
  mode="cat"
else
  echo "error: erofs-utils not found (brew install erofs-utils)" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'chmod -R u+w "$WORK" 2>/dev/null || true; rm -rf "$WORK"' EXIT

# name  image file  output
JOBS=(
  "debian debian.erofs debian-13-packages.tsv"
  "alpine alpine.erofs alpine-3.24-packages.tsv"
)

status=0
for job in "${JOBS[@]}"; do
  read -r distro file tsv <<<"$job"
  image="$WEB/$file"
  if [[ ! -f "$image" ]]; then
    echo "error: $image missing (run Scripts/fetch-distros.sh)" >&2
    exit 1
  fi
  root=""
  if [[ "$mode" == "extract" ]]; then
    root="$WORK/$distro"
    mkdir -p "$root"
    echo "==> $file: fsck.erofs --extract"
    # Device nodes and ownership can't be recreated without root; only regular
    # files are read below, so a partial extraction of specials is fine.
    fsck.erofs --extract="$root" --no-preserve "$image" >/dev/null 2>"$WORK/$distro.fsck.log" \
      || echo "warning: fsck.erofs reported errors (see below); continuing" >&2
    grep -v '^$' "$WORK/$distro.fsck.log" | head -20 >&2 || true
  else
    echo "==> $file: dump.erofs --cat"
  fi
  python3 -I - "$distro" "$image" "$WEB/build-info.json" "$OUT/$tsv" "$mode" "$root" <<'PY' || status=$?
import datetime
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.parse

distro, image, build_info, out, mode, root = sys.argv[1:7]

entry = next(d for d in json.load(open(build_info))["distros"] if d["name"] == distro)
h = hashlib.sha256()
with open(image, "rb") as f:
    for chunk in iter(lambda: f.read(1 << 20), b""):
        h.update(chunk)
if h.hexdigest() != entry["sha256"]:
    sys.exit(f"error: {image}: sha256 {h.hexdigest()}, build-info.json says {entry['sha256']}")


def resolve(path):
    """Resolves `path` (absolute, inside the image) against the extracted root,
    following symlinks without ever leaving the root."""
    parts = [p for p in path.split("/") if p]
    done = []
    hops = 0
    while parts:
        part = parts.pop(0)
        if part == "..":
            if done:
                done.pop()
            continue
        if part == ".":
            continue
        host = os.path.join(root, *done, part)
        if os.path.islink(host):
            hops += 1
            if hops > 40:
                return None
            target = os.readlink(host)
            if target.startswith("/"):
                done = []
            parts = [p for p in target.split("/") if p] + parts
            continue
        done.append(part)
    return os.path.join(root, *done)


def read(path):
    """The text of a regular file in the image, or None."""
    if mode == "cat":
        r = subprocess.run(["dump.erofs", "--cat", f"--path={path}", image], capture_output=True)
        if r.returncode != 0 or not r.stdout:
            return None
        return r.stdout.decode("utf-8", "replace")
    host = resolve(path)
    if host is None or not os.path.isfile(host):
        return None
    with open(host, "rb") as f:
        return f.read().decode("utf-8", "replace")


def first(*paths):
    for p in paths:
        text = read(p)
        if text is not None:
            return text
    return None


def clean(s):
    return re.sub(r"\s+", " ", s or "").strip()


def stanzas(text, sep):
    """deb822-style records: blank-line separated, continuation lines folded."""
    for block in re.split(r"\n\s*\n", text):
        fields, last = {}, None
        for line in block.splitlines():
            if not line.strip():
                continue
            if line[0] in " \t" and last:
                fields[last] += "\n" + line.strip()
                continue
            key, _, value = line.partition(sep)
            last = key.strip()
            fields[last] = value.strip()
        if fields:
            yield fields


def q(version):
    return urllib.parse.quote(version, safe="+~._-")


rows, missing = [], []

if distro == "debian":
    status = read("/var/lib/dpkg/status")
    if status is None:
        sys.exit("error: no /var/lib/dpkg/status in the Debian image")
    for p in stanzas(status, ":"):
        if "Package" not in p or "install ok installed" not in p.get("Status", ""):
            continue
        name, version = p["Package"], p.get("Version", "")
        src, srcver = name, version
        if p.get("Source"):
            m = re.match(r"(\S+)(?:\s+\((.+)\))?", p["Source"])
            src, srcver = m.group(1), m.group(2) or version
        copyright = first(f"/usr/share/doc/{name}/copyright", f"/usr/share/doc/{src}/copyright")
        if copyright is None:
            license_ = "MISSING (no /usr/share/doc copyright file in the image)"
            missing.append(name)
        elif re.search(r"(?mi)^Format:\s*\S*(dep5|copyright-format)", copyright):
            seen = []
            for m in re.finditer(r"(?mi)^License:[ \t]*(\S[^\n]*)", copyright):
                lic = clean(m.group(1))
                if lic and lic not in seen:
                    seen.append(lic)
            license_ = "; ".join(seen) or "unknown (see copyright)"
        else:
            license_ = "unknown (see copyright)"
        url = (f"https://snapshot.debian.org/package/{src}/{q(srcver)}/ "
               f"https://sources.debian.org/src/{src}/{q(srcver)}/")
        rows.append((name, version, src, srcver, license_, url))
else:
    db = first("/usr/lib/apk/db/installed", "/lib/apk/db/installed")
    if db is None:
        sys.exit("error: no lib/apk/db/installed in the Alpine image")
    for p in stanzas(db, ":"):
        if "P" not in p:
            continue
        name, version = p["P"], p.get("V", "")
        origin, commit = p.get("o", name), p.get("c", "")
        url = (f"https://gitlab.alpinelinux.org/alpine/aports/-/tree/{commit}"
               if commit else "https://gitlab.alpinelinux.org/alpine/aports/-/tree/v3.24.4")
        # aports has no per-package version tag; the source is the APKBUILD in
        # main/<origin> (or community/<origin>) at that commit.
        rows.append((name, version, origin, version, clean(p.get("L")) or "unknown", url))

if not rows:
    sys.exit(f"error: no installed packages found in {image}")
rows.sort(key=lambda r: r[0])
today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
with open(out, "w", encoding="utf-8", newline="\n") as f:
    f.write(f"# image: {entry['image']}\n")
    f.write(f"# file: {entry['file']}\n")
    f.write(f"# sha256: {entry['sha256']}\n")
    f.write(f"# generated: {today} by Scripts/gen-manifests.sh\n")
    if distro == "alpine":
        f.write("# aports: https://gitlab.alpinelinux.org/alpine/aports/-/tree/v3.24.4 "
                "(source = aports origin; source_url = the package's aports commit)\n")
    f.write("name\tversion\tsource\tsource_version\tlicense\tsource_url\n")
    for r in rows:
        f.write("\t".join(clean(c) for c in r) + "\n")
print(f"{out}: {len(rows)} packages")
if missing:
    print(f"error: {len(missing)} Debian packages have no copyright file in the image: "
          + " ".join(missing), file=sys.stderr)
    if os.environ.get("ALLOW_MISSING_COPYRIGHT") != "1":
        sys.exit(3)
PY
done
exit "$status"
