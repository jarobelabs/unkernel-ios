#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Provision App Store signing and write manual exportOptions for CI publish.

The publish archive signs the first-party target with Manual + Apple
Distribution. A manually signed archive must be exported manually, so with
the App Store Connect API key this script:

  1. registers dev.jarobe.unkernel (platform IOS) if missing, so the first
     publish needs no developer-portal step
  2. enables the capabilities the target's .entitlements needs (none today;
     ASSOCIATED_DOMAINS if it ever gains them). App Groups are deliberately
     unsupported: the ASC API cannot create or assign a group identifier.
  3. reuses an active IOS_APP_STORE profile per bundle ID that is signed by
     the CI Distribution certificate and grants those entitlements; stale
     CI-created profiles (invalid, or predating a capability change) are
     deleted and a fresh profile is created
  4. installs the .mobileprovision files where Xcode looks
  5. writes an exportOptions.plist that names those profiles
  6. writes a JSON signing map so apply_ci_signing.py can set the target's
     PROVISIONING_PROFILE_SPECIFIER on Unkernel's Release configuration

Never prints the key or profile bytes.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import plistlib
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

from ci_signing import (
    FIRST_PARTY_BUNDLE_IDS,
    FIRST_PARTY_TARGETS,
    P12_SECRET,
    TEAM_ID,
    load_entitlements,
    normalize_serial,
    profile_entitlements,
    profile_problems,
    required_capabilities,
)

API_ROOT = "https://api.appstoreconnect.apple.com"
BUNDLE_IDS = FIRST_PARTY_BUNDLE_IDS
PROFILE_TYPE = "IOS_APP_STORE"
# Only profiles with this prefix (created by this script) are ever deleted.
CI_PROFILE_PREFIX = "CI App Store "
DISTRIBUTION_CERT_TYPES = ("DISTRIBUTION", "IOS_DISTRIBUTION")
IDENTITY_BY_CERT_TYPE = {
    "DISTRIBUTION": "Apple Distribution",
    "IOS_DISTRIBUTION": "iPhone Distribution",
}
PROFILE_DIRS = (
    Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
    Path.home() / "Library/MobileDevice/Provisioning Profiles",
)


class AppStoreConnect:
    def __init__(self, key_id: str, issuer_id: str, key_path: Path) -> None:
        self.key_id = key_id
        self.issuer_id = issuer_id
        self.private_key = key_path.read_text()

    def _token(self) -> str:
        import jwt

        now = int(time.time())
        return jwt.encode(
            {
                "iss": self.issuer_id,
                "iat": now,
                "exp": now + 20 * 60,
                "aud": "appstoreconnect-v1",
            },
            self.private_key,
            algorithm="ES256",
            headers={"kid": self.key_id, "typ": "JWT"},
        )

    def request(
        self,
        method: str,
        path: str,
        body: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        payload = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(
            f"{API_ROOT}{path}",
            data=payload,
            method=method,
            headers={
                "Authorization": f"Bearer {self._token()}",
                "Content-Type": "application/json",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                response_body = response.read()
        except urllib.error.HTTPError as error:
            details = error.read().decode(errors="replace")
            raise AppStoreConnectError(
                error.code,
                f"App Store Connect {method} {path} returned "
                f"{error.code}: {details[:2_000]}",
            ) from error
        return json.loads(response_body) if response_body else {}


class AppStoreConnectError(RuntimeError):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def query_path(resource: str, parameters: dict[str, str | int]) -> str:
    return f"{resource}?{urllib.parse.urlencode(parameters)}"


def paginate(
    client: AppStoreConnect,
    path: str,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    rows: list[dict[str, Any]] = []
    included: list[dict[str, Any]] = []
    next_path: str | None = path
    while next_path:
        if next_path.startswith("http"):
            parsed = urllib.parse.urlparse(next_path)
            next_path = parsed.path
            if parsed.query:
                next_path = f"{next_path}?{parsed.query}"
        response = client.request("GET", next_path)
        rows.extend(response.get("data") or [])
        included.extend(response.get("included") or [])
        next_link = (response.get("links") or {}).get("next")
        next_path = next_link
    return rows, included


# --- bundle IDs and capabilities ------------------------------------------


def find_bundle_resource(client: AppStoreConnect, identifier: str) -> str | None:
    response = client.request(
        "GET",
        query_path("/v1/bundleIds", {"filter[identifier]": identifier, "limit": 200}),
    )
    # filter[identifier] is a prefix/contains match; keep only the exact ID.
    rows = [
        row
        for row in response.get("data") or []
        if (row.get("attributes") or {}).get("identifier") == identifier
    ]
    if len(rows) > 1:
        raise RuntimeError(f"Expected one bundle ID resource for {identifier}, found {len(rows)}")
    return rows[0]["id"] if rows else None


def ensure_bundle_id(client: AppStoreConnect, identifier: str, name: str) -> str:
    existing = find_bundle_resource(client, identifier)
    if existing:
        return existing
    print(f"Registering bundle ID {identifier} (IOS)", flush=True)
    response = client.request(
        "POST",
        "/v1/bundleIds",
        {
            "data": {
                "type": "bundleIds",
                "attributes": {
                    "identifier": identifier,
                    "name": name,
                    "platform": "IOS",
                },
            }
        },
    )
    return response["data"]["id"]


def enabled_capabilities(client: AppStoreConnect, bundle_resource: str) -> set[str]:
    rows, _ = paginate(
        client,
        f"/v1/bundleIds/{bundle_resource}/bundleIdCapabilities",
    )
    return {
        (row.get("attributes") or {}).get("capabilityType", "")
        for row in rows
    }


def ensure_capabilities(
    client: AppStoreConnect,
    identifier: str,
    bundle_resource: str,
    capabilities: list[str],
) -> list[str]:
    """Enable missing capabilities; return the ones that were added."""
    enabled = enabled_capabilities(client, bundle_resource)
    added: list[str] = []
    for capability in capabilities:
        if capability in enabled:
            continue
        print(f"Enabling {capability} on {identifier}", flush=True)
        try:
            client.request(
                "POST",
                "/v1/bundleIdCapabilities",
                {
                    "data": {
                        "type": "bundleIdCapabilities",
                        "attributes": {"capabilityType": capability},
                        "relationships": {
                            "bundleId": {
                                "data": {"type": "bundleIds", "id": bundle_resource}
                            }
                        },
                    }
                },
            )
        except AppStoreConnectError as error:
            # Enabled concurrently (or listed lazily): already in the state we want.
            if error.status != 409:
                raise
        added.append(capability)
    return added


# --- certificate ----------------------------------------------------------


def find_distribution_certificate(
    client: AppStoreConnect,
    serial: str = "",
) -> tuple[str, str]:
    """The Distribution cert matching the imported p12 (else newest-expiring)."""
    candidates: list[tuple[str, str, str, str]] = []
    for cert_type in DISTRIBUTION_CERT_TYPES:
        response = client.request(
            "GET",
            query_path(
                "/v1/certificates",
                {"filter[certificateType]": cert_type, "limit": 200},
            ),
        )
        for row in response.get("data") or []:
            attributes = row.get("attributes") or {}
            candidates.append(
                (
                    attributes.get("expirationDate") or "",
                    row["id"],
                    cert_type,
                    normalize_serial(attributes.get("serialNumber") or ""),
                )
            )
    if serial:
        wanted = normalize_serial(serial)
        matching = [c for c in candidates if c[3] == wanted]
        if not matching:
            raise RuntimeError(
                f"The imported {P12_SECRET} (serial {serial}) is not an active "
                f"Distribution certificate of team {TEAM_ID} in App Store Connect. "
                "It may be revoked or expired; rotate the secret."
            )
        candidates = matching
    if candidates:
        _, cert_id, cert_type, _ = max(candidates)
        return cert_id, cert_type
    raise RuntimeError(
        "No Apple Distribution / iOS Distribution certificate in App Store Connect. "
        f"The publish job's {P12_SECRET} must be that identity."
    )


# --- profiles -------------------------------------------------------------


def list_store_profiles(client: AppStoreConnect) -> dict[str, list[dict[str, Any]]]:
    """Every IOS_APP_STORE profile (any state) for our bundle IDs."""
    rows, included = paginate(
        client,
        query_path(
            "/v1/profiles",
            {
                "filter[profileType]": PROFILE_TYPE,
                "include": "bundleId,certificates",
                "limit": 200,
                "limit[certificates]": 50,
            },
        ),
    )
    bundles = {
        item["id"]: (item.get("attributes") or {}).get("identifier")
        for item in included
        if item.get("type") == "bundleIds"
    }
    found: dict[str, list[dict[str, Any]]] = {bundle: [] for bundle in BUNDLE_IDS}
    for profile in rows:
        attributes = profile.get("attributes") or {}
        relationships = profile.get("relationships") or {}
        rel = (relationships.get("bundleId") or {}).get("data") or {}
        bundle_id = bundles.get(rel.get("id", ""))
        if not bundle_id and rel.get("id"):
            related = client.request("GET", f"/v1/bundleIds/{rel['id']}")
            bundle_id = (related.get("data") or {}).get("attributes", {}).get("identifier")
            bundles[rel["id"]] = bundle_id
        if bundle_id not in found:
            continue
        cert_rel = (relationships.get("certificates") or {}).get("data") or []
        found[bundle_id].append(
            {
                "id": profile["id"],
                "name": attributes.get("name") or profile["id"],
                "uuid": attributes.get("uuid") or profile["id"],
                "state": attributes.get("profileState") or "",
                "certificates": {c.get("id") for c in cert_rel},
            }
        )
    return found


def fetch_profile_content(client: AppStoreConnect, profile_id: str) -> bytes:
    response = client.request("GET", f"/v1/profiles/{profile_id}")
    content = (response.get("data") or {}).get("attributes", {}).get("profileContent")
    if not content:
        raise RuntimeError(f"Profile {profile_id} had no profileContent")
    return base64.b64decode(content)


def delete_profile(client: AppStoreConnect, profile: dict[str, Any], reason: str) -> None:
    print(f"Deleting stale profile {profile['name']} ({reason})", flush=True)
    try:
        client.request("DELETE", f"/v1/profiles/{profile['id']}")
    except AppStoreConnectError as error:
        if error.status != 404:
            raise


def create_store_profile(
    client: AppStoreConnect,
    bundle_id: str,
    bundle_resource: str,
    cert_id: str,
) -> dict[str, Any]:
    stamp = time.strftime("%Y%m%d%H%M%S", time.gmtime())
    response = client.request(
        "POST",
        "/v1/profiles",
        {
            "data": {
                "type": "profiles",
                "attributes": {
                    "name": f"{CI_PROFILE_PREFIX}{bundle_id} {cert_id[-6:]} {stamp}",
                    "profileType": PROFILE_TYPE,
                },
                "relationships": {
                    "bundleId": {
                        "data": {"type": "bundleIds", "id": bundle_resource}
                    },
                    "certificates": {
                        "data": [{"type": "certificates", "id": cert_id}]
                    },
                },
            }
        },
    )
    profile = response.get("data") or {}
    attributes = profile.get("attributes") or {}
    print(f"Created {attributes.get('name') or profile['id']} for {bundle_id}", flush=True)
    content = attributes.get("profileContent")
    return {
        "id": profile["id"],
        "name": attributes.get("name") or profile["id"],
        "uuid": attributes.get("uuid") or profile["id"],
        "content": base64.b64decode(content) if content else None,
    }


def select_profile(
    client: AppStoreConnect,
    bundle_id: str,
    candidates: list[dict[str, Any]],
    *,
    cert_id: str,
    entitlements: dict[str, Any],
    capabilities_changed: bool,
) -> dict[str, Any] | None:
    """Reuse a valid profile; delete stale CI-created ones. None = create one."""
    chosen: dict[str, Any] | None = None
    for profile in candidates:
        ours = profile["name"].startswith(CI_PROFILE_PREFIX)
        if profile["state"] != "ACTIVE":
            if ours:
                delete_profile(client, profile, f"state {profile['state']}")
            continue
        if cert_id not in profile["certificates"]:
            # Signed by another Distribution cert; cannot sign with the CI p12.
            continue
        if capabilities_changed:
            if ours:
                delete_profile(client, profile, "bundle ID capabilities changed")
            continue
        if chosen is not None:
            continue
        content = fetch_profile_content(client, profile["id"])
        problems = profile_problems(profile_entitlements(content), entitlements)
        if problems:
            if ours:
                delete_profile(client, profile, "; ".join(problems))
            continue
        chosen = {**profile, "content": content}
    return chosen


def install_profile(uuid: str, content: bytes) -> None:
    filename = f"{uuid}.mobileprovision"
    for directory in PROFILE_DIRS:
        directory.mkdir(parents=True, exist_ok=True)
        (directory / filename).write_bytes(content)


def export_options(profiles: dict[str, str], identity: str) -> dict[str, Any]:
    return {
        "method": "app-store-connect",
        "destination": "upload",
        "signingStyle": "manual",
        "signingCertificate": identity,
        "teamID": TEAM_ID,
        "uploadSymbols": True,
        "manageAppVersionAndBuildNumber": False,
        "provisioningProfiles": profiles,
    }


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--output",
        type=Path,
        required=True,
        help="Path to write the manual exportOptions.plist",
    )
    parser.add_argument(
        "--map-output",
        type=Path,
        help="Path to write bundle-id → {name, uuid} JSON for apply_ci_signing.py",
    )
    parser.add_argument(
        "--repo-root",
        type=Path,
        default=Path(__file__).resolve().parent.parent,
        help="Checkout root holding the targets' .entitlements files",
    )
    parser.add_argument(
        "--certificate-serial",
        default=os.environ.get("CI_SIGNING_CERT_SERIAL", ""),
        help="Serial of the imported Distribution cert (verify_ci_signing_identity.py)",
    )
    parser.add_argument(
        "--key-path",
        type=Path,
        default=Path(os.environ.get("ASC_KEY_PATH", "")),
    )
    parser.add_argument("--key-id", default=os.environ.get("ASC_KEY_ID", ""))
    parser.add_argument("--issuer-id", default=os.environ.get("ASC_ISSUER_ID", ""))
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not args.key_id or not args.issuer_id or not args.key_path.is_file():
        print("error: ASC_KEY_ID, ASC_ISSUER_ID, and ASC_KEY_PATH are required", file=sys.stderr)
        return 2

    client = AppStoreConnect(args.key_id, args.issuer_id, args.key_path)
    cert_id, cert_type = find_distribution_certificate(client, args.certificate_serial)
    identity = IDENTITY_BY_CERT_TYPE[cert_type]
    print(f"Distribution certificate: {cert_id} ({cert_type} -> {identity})", flush=True)

    resources: dict[str, str] = {}
    entitlements: dict[str, dict[str, Any]] = {}
    changed: dict[str, bool] = {}
    for bundle_id, (target, entitlements_path, portal_name) in FIRST_PARTY_TARGETS.items():
        entitlements[bundle_id] = load_entitlements(
            args.repo_root / entitlements_path if entitlements_path else None
        )
        capabilities = required_capabilities(entitlements[bundle_id])
        resources[bundle_id] = ensure_bundle_id(client, bundle_id, portal_name)
        added = ensure_capabilities(client, bundle_id, resources[bundle_id], capabilities)
        changed[bundle_id] = bool(added)
        print(
            f"{target} ({bundle_id}): capabilities {', '.join(capabilities) or 'none'}",
            flush=True,
        )

    existing = list_store_profiles(client)
    names: dict[str, str] = {}
    signing_map: dict[str, dict[str, str]] = {}
    failed = False
    for bundle_id in BUNDLE_IDS:
        profile = select_profile(
            client,
            bundle_id,
            existing[bundle_id],
            cert_id=cert_id,
            entitlements=entitlements[bundle_id],
            capabilities_changed=changed[bundle_id],
        )
        if profile is None:
            profile = create_store_profile(client, bundle_id, resources[bundle_id], cert_id)
            if profile["content"] is None:
                profile["content"] = fetch_profile_content(client, profile["id"])
            problems = profile_problems(
                profile_entitlements(profile["content"]), entitlements[bundle_id]
            )
            if problems:
                failed = True
                print(
                    f"::error::Fresh App Store profile for {bundle_id} is "
                    f"{'; '.join(problems)} even after enabling the capability.",
                    flush=True,
                )
                continue

        install_profile(profile["uuid"], profile["content"])
        names[bundle_id] = profile["name"]
        signing_map[bundle_id] = {
            "name": profile["name"],
            "uuid": profile["uuid"],
            "identity": identity,
        }
        print(f"Installed {profile['name']} for {bundle_id}", flush=True)

    if failed:
        return 1

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(plistlib.dumps(export_options(names, identity)))
    print(f"Wrote {args.output}", flush=True)
    if args.map_output:
        args.map_output.parent.mkdir(parents=True, exist_ok=True)
        args.map_output.write_text(json.dumps(signing_map, indent=2) + "\n")
        print(f"Wrote {args.map_output}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
