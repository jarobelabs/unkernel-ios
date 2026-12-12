#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Patch first-party Release configs for Manual Apple Distribution archive.

project.yml stays Automatic. A global xcodebuild CODE_SIGN_IDENTITY forces
SPM resource-bundle targets to demand iOS Distribution. This writes Manual
+ Apple Distribution + the installed App Store profile onto only the
Unkernel Release configuration.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from ci_signing import (
    ARCHIVE_CONFIGURATION,
    FIRST_PARTY_BUNDLE_IDS,
    MANUAL_IDENTITY,
    patch_first_party_signing,
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--project",
        type=Path,
        default=Path("Unkernel.xcodeproj/project.pbxproj"),
        help="Generated pbxproj to patch in place",
    )
    parser.add_argument(
        "--map",
        type=Path,
        required=True,
        help="JSON map of bundle id → {name, uuid} from prepare_appstore_signing.py",
    )
    parser.add_argument(
        "--configuration",
        default=ARCHIVE_CONFIGURATION,
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not args.project.is_file():
        print(f"error: pbxproj not found: {args.project}", file=sys.stderr)
        return 2
    if not args.map.is_file():
        print(f"error: signing map not found: {args.map}", file=sys.stderr)
        return 2

    profiles = json.loads(args.map.read_text())
    if not isinstance(profiles, dict):
        print("error: signing map must be an object of bundle id → profile", file=sys.stderr)
        return 2

    try:
        patched, bundles = patch_first_party_signing(
            args.project.read_text(),
            profiles,
            configuration=args.configuration,
        )
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    args.project.write_text(patched)
    for bundle_id in FIRST_PARTY_BUNDLE_IDS:
        if bundle_id in bundles:
            name = profiles[bundle_id].get("name") or profiles[bundle_id].get("uuid")
            identity = profiles[bundle_id].get("identity") or MANUAL_IDENTITY
            print(
                f"Release {bundle_id}: Manual / {identity} / {name}",
                flush=True,
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
