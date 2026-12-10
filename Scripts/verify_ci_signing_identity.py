#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fail publish if the isolated CI keychain is not Apple Distribution.

APPLE_DISTRIBUTION_CERT_P12 must be the team's Apple Distribution / iOS
Distribution identity. A Development p12 (including the revoked serial
62917B0CF637147910736DF0A127351E) cannot sign TestFlight archives. This
check fails with a rotate-secret message instead of deleting the imported
identity and continuing.

On success the Distribution cert's serial is exported as
CI_SIGNING_CERT_SERIAL (via $GITHUB_ENV) so prepare_appstore_signing.py
builds profiles for exactly that certificate.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path

from ci_signing import classify_signing_certificate, verification_failure


def run(args: list[str], *, input_text: str | None = None) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            args,
            input=input_text,
            text=True,
            capture_output=True,
            check=False,
        )
    except FileNotFoundError:
        return subprocess.CompletedProcess(args, 127, "", f"{args[0]} not found")


def pems_in(keychain: str) -> list[str]:
    dumped = run(["security", "find-certificate", "-a", "-p", keychain])
    if dumped.returncode != 0 or not dumped.stdout.strip():
        return []
    chunks: list[str] = []
    current: list[str] = []
    for line in dumped.stdout.splitlines(keepends=True):
        current.append(line)
        if "-----END CERTIFICATE-----" in line:
            chunks.append("".join(current))
            current = []
    return chunks


def openssl_field(pem: str, *openssl_args: str) -> str:
    result = run(["openssl", "x509", "-noout", *openssl_args], input_text=pem)
    if result.returncode != 0:
        return ""
    line = result.stdout.strip()
    if "=" not in line:
        return line
    return line.split("=", 1)[1].strip()


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--keychain",
        default=os.environ.get("CI_SIGNING_KEYCHAIN", ""),
        help="Isolated CI keychain that just received APPLE_DISTRIBUTION_CERT_P12",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    keychain = Path(args.keychain).expanduser() if args.keychain else None
    if keychain is None or not keychain.is_file():
        print(
            "error: CI keychain path is missing. Pass --keychain or CI_SIGNING_KEYCHAIN.",
            file=sys.stderr,
        )
        return 2

    kinds: list[str] = []
    serials: list[str] = []
    distribution_serials: list[str] = []
    for pem in pems_in(str(keychain)):
        subject = run(["openssl", "x509", "-noout", "-subject"], input_text=pem).stdout.strip()
        serial = openssl_field(pem, "-serial").upper()
        kind = classify_signing_certificate(subject=subject, serial=serial)
        kinds.append(kind)
        serials.append(serial)
        if kind == "distribution" and serial:
            distribution_serials.append(serial)
        print(f"Imported identity: {kind} serial={serial or 'unknown'}", flush=True)

    failure = verification_failure(kinds, serials)
    if failure:
        print(failure, file=sys.stderr)
        return 1
    print("CI keychain holds Apple Distribution — ok", flush=True)
    github_env = os.environ.get("GITHUB_ENV")
    if github_env and len(distribution_serials) == 1:
        with open(github_env, "a", encoding="utf-8") as handle:
            handle.write(f"CI_SIGNING_CERT_SERIAL={distribution_serials[0]}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
