# SPDX-License-Identifier: GPL-2.0-or-later
"""Shared helpers for TestFlight publish signing.

Used by the isolated-keychain import check, App Store profile preparation,
and the first-party pbxproj Manual/Distribution patch. No certificates are
stored here.
"""

from __future__ import annotations

import plistlib
import re
from pathlib import Path
from typing import Any

# A revoked team Development cert (team-wide, so it can turn up here too).
STALE_DEVELOPMENT_SERIAL = "62917B0CF637147910736DF0A127351E"
TEAM_ID = "93ULHT2WRG"
REPO = "jarobelabs/unkernel-ios"
P12_SECRET = "APPLE_DISTRIBUTION_CERT_P12"
P12_PASSWORD_SECRET = "APPLE_DISTRIBUTION_CERT_PASSWORD"

# bundle id -> (Xcode target, entitlements file relative to the repo root or
# None when the target has no entitlements, name used when registering the
# bundle ID in the developer portal).
FIRST_PARTY_TARGETS: dict[str, tuple[str, str | None, str]] = {
    "dev.jarobe.unkernel": (
        "Unkernel",
        None,
        "Unkernel",
    ),
}
FIRST_PARTY_BUNDLE_IDS = tuple(FIRST_PARTY_TARGETS)

# No App Groups: the ASC API can enable the capability but cannot create or
# assign a group identifier, so a target that needed one could not be
# provisioned from CI alone. Unkernel has no entitlements today.
ASSOCIATED_DOMAINS_ENTITLEMENT = "com.apple.developer.associated-domains"
# Entitlement key in the target's .entitlements -> ASC bundleIdCapability type.
CAPABILITY_BY_ENTITLEMENT = {
    ASSOCIATED_DOMAINS_ENTITLEMENT: "ASSOCIATED_DOMAINS",
}

# Default; the signing map may override per entry ("identity") to match the
# certificate type in ASC (iOS Distribution certs sign as "iPhone Distribution").
MANUAL_IDENTITY = "Apple Distribution"
ARCHIVE_CONFIGURATION = "Release"

_BUNDLE_RE = re.compile(
    r"^\s*PRODUCT_BUNDLE_IDENTIFIER\s*=\s*\"?([^\";]+?)\"?\s*;",
    re.MULTILINE,
)
_NAME_RE = re.compile(r"name\s*=\s*\"?([^\";]+?)\"?\s*;")
_SDK_IDENTITY_RE = re.compile(
    r'^[ \t]*"CODE_SIGN_IDENTITY\[sdk=[^\]]+\]"\s*=\s*[^;]*;\n?',
    re.MULTILINE,
)


def load_entitlements(path: Path | None) -> dict[str, Any]:
    """The target's entitlements; a target without a file (None) has none."""
    if path is None:
        return {}
    with path.open("rb") as handle:
        loaded = plistlib.load(handle)
    if not isinstance(loaded, dict):
        raise ValueError(f"{path} is not an entitlements dictionary")
    return loaded


def required_capabilities(entitlements: dict[str, Any]) -> list[str]:
    """ASC capability types the target's entitlements depend on."""
    return [
        capability
        for key, capability in CAPABILITY_BY_ENTITLEMENT.items()
        if entitlements.get(key)
    ]


def profile_entitlements(content: bytes) -> dict[str, Any]:
    """Entitlements from a .mobileprovision (a CMS envelope around an XML plist)."""
    start = content.find(b"<?xml")
    end = content.find(b"</plist>")
    if start < 0 or end < 0:
        raise ValueError("provisioning profile has no embedded plist")
    plist = plistlib.loads(content[start : end + len(b"</plist>")])
    return plist.get("Entitlements") or {}


def profile_problems(
    granted: dict[str, Any],
    entitlements: dict[str, Any],
) -> list[str]:
    """What the target's entitlements need that the profile does not grant."""
    problems: list[str] = []
    if entitlements.get(ASSOCIATED_DOMAINS_ENTITLEMENT) and not granted.get(
        ASSOCIATED_DOMAINS_ENTITLEMENT
    ):
        problems.append("missing Associated Domains")
    return problems


def classify_signing_certificate(*, subject: str, serial: str) -> str:
    """Classify a codesigning cert from openssl subject + serial (no PEM)."""
    serial_norm = serial.upper().replace(":", "")
    text = subject.lower()
    if serial_norm == STALE_DEVELOPMENT_SERIAL:
        return "stale-development"
    if "apple development" in text or "iphone developer" in text:
        return "development"
    if (
        "apple distribution" in text
        or "iphone distribution" in text
        or "ios distribution" in text
    ):
        return "distribution"
    return "other"


def normalize_serial(serial: str) -> str:
    return serial.upper().replace(":", "").lstrip("0")


def verification_failure(kinds: list[str], serials: list[str]) -> str | None:
    """Return an actionable error if the imported p12 is not Apple Distribution."""
    if "distribution" in kinds:
        return None
    serial_note = ", ".join(serial or "unknown" for serial in serials) or "none"
    if not kinds:
        return (
            "error: isolated CI keychain has no codesigning certificate. "
            f"Import of {P12_SECRET} produced no identity."
        )
    stale = "stale-development" in kinds
    serial_hint = (
        f" (serial {STALE_DEVELOPMENT_SERIAL})"
        if stale
        else f" (serial {serial_note})"
    )
    stale_line = ""
    if stale:
        stale_line = (
            f"\nDo not reuse the revoked Development cert "
            f"(serial {STALE_DEVELOPMENT_SERIAL})."
        )
    return (
        f"error: {P12_SECRET} is not Apple Distribution"
        f"{serial_hint}.\n"
        "\n"
        "The isolated CI keychain must keep a Distribution identity so archive "
        "can sign Unkernel. This job will not delete that imported identity.\n"
        "\n"
        "Rotate the GitHub secrets to a .p12 that contains Apple Distribution / "
        f"iOS Distribution for team {TEAM_ID} and its private key:\n"
        "\n"
        "  1. Developer portal → Certificates → Apple Distribution (create if needed)\n"
        "  2. Export that certificate + private key from Keychain Access as a .p12\n"
        f"  3. gh secret set {P12_SECRET} --repo {REPO} "
        "< <(base64 < cert.p12)\n"
        f"  4. gh secret set {P12_PASSWORD_SECRET} --repo {REPO} "
        "--body '<p12-password>'\n"
        f"{stale_line}"
    )


def pbx_quote(value: str) -> str:
    if re.fullmatch(r"[A-Za-z0-9._/-]+", value):
        return value
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def _upsert_setting(body: str, key: str, value: str) -> str:
    rendered = f"{key} = {pbx_quote(value)};"
    exact = re.compile(rf"^([ \t]*){re.escape(key)}\s*=\s*[^;]*;", re.MULTILINE)
    match = exact.search(body)
    if match:
        return exact.sub(lambda m: f"{m.group(1)}{rendered}", body, count=1)
    indent_match = re.search(r"^([ \t]+)\S", body, re.MULTILINE)
    indent = indent_match.group(1) if indent_match else "\t\t\t\t"
    insertion = f"{indent}{rendered}\n"
    if body.startswith("\n"):
        return "\n" + insertion + body[1:]
    return insertion + body


def _match_brace(text: str, open_idx: int) -> int:
    if open_idx >= len(text) or text[open_idx] != "{":
        raise ValueError("expected '{' at buildSettings")
    depth = 0
    for index in range(open_idx, len(text)):
        char = text[index]
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return index
    raise ValueError("unbalanced braces in pbxproj buildSettings")


def _iter_build_settings(text: str) -> list[tuple[int, int, str, str]]:
    """Return (body_start, body_end, settings_body, configuration_name) spans."""
    found: list[tuple[int, int, str, str]] = []
    idx = 0
    while True:
        marker = text.find("isa = XCBuildConfiguration;", idx)
        if marker < 0:
            break
        settings_kw = text.find("buildSettings = {", marker)
        next_marker = text.find("isa = XCBuildConfiguration;", marker + 1)
        if settings_kw < 0 or (next_marker != -1 and settings_kw > next_marker):
            idx = marker + 1
            continue
        open_brace = settings_kw + len("buildSettings = ")
        close_brace = _match_brace(text, open_brace)
        body = text[open_brace + 1 : close_brace]
        after = text[close_brace + 1 : close_brace + 240]
        name_match = _NAME_RE.search(after)
        name = name_match.group(1).strip() if name_match else ""
        found.append((open_brace + 1, close_brace, body, name))
        idx = close_brace
    return found


def patch_first_party_signing(
    pbxproj: str,
    profiles: dict[str, dict[str, str]],
    *,
    configuration: str = ARCHIVE_CONFIGURATION,
) -> tuple[str, list[str]]:
    """Set Manual + Distribution + profile only on first-party target configs.

    SPM / package product configs are left alone so a global identity is not
    forced onto resource-bundle targets.
    """
    missing_profiles = [
        bundle for bundle in FIRST_PARTY_BUNDLE_IDS if bundle not in profiles
    ]
    if missing_profiles:
        raise ValueError(
            "signing map is missing App Store profiles for: "
            + ", ".join(missing_profiles)
        )

    patched_bundles: list[str] = []
    replacements: list[tuple[int, int, str]] = []
    for start, end, body, name in _iter_build_settings(pbxproj):
        if name != configuration:
            continue
        bundle_match = _BUNDLE_RE.search(body)
        if not bundle_match:
            continue
        bundle_id = bundle_match.group(1).strip()
        if bundle_id not in profiles:
            continue
        profile = profiles[bundle_id]
        specifier = profile.get("name") or profile.get("uuid")
        uuid = profile.get("uuid") or ""
        if not specifier:
            raise ValueError(f"signing map entry for {bundle_id} has no name/uuid")
        updated = _SDK_IDENTITY_RE.sub("", body)
        updated = _upsert_setting(updated, "CODE_SIGN_STYLE", "Manual")
        updated = _upsert_setting(
            updated, "CODE_SIGN_IDENTITY", profile.get("identity") or MANUAL_IDENTITY
        )
        updated = _upsert_setting(updated, "PROVISIONING_PROFILE_SPECIFIER", specifier)
        if uuid:
            updated = _upsert_setting(updated, "PROVISIONING_PROFILE", uuid)
        updated = _upsert_setting(updated, "DEVELOPMENT_TEAM", TEAM_ID)
        replacements.append((start, end, updated))
        if bundle_id not in patched_bundles:
            patched_bundles.append(bundle_id)

    missing = [bundle for bundle in FIRST_PARTY_BUNDLE_IDS if bundle not in patched_bundles]
    if missing:
        raise ValueError(
            f"no {configuration} XCBuildConfiguration with PRODUCT_BUNDLE_IDENTIFIER "
            f"for: {', '.join(missing)}"
        )

    pieces: list[str] = []
    cursor = 0
    for start, end, updated in replacements:
        pieces.append(pbxproj[cursor:start])
        pieces.append(updated)
        cursor = end
    pieces.append(pbxproj[cursor:])
    return "".join(pieces), patched_bundles
