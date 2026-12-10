#!/usr/bin/env python3
"""Make an uploaded Unkernel build available to every internal TestFlight group."""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

API_ROOT = "https://api.appstoreconnect.apple.com"
TERMINAL_FAILURE_STATES = {"FAILED", "INVALID"}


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
            raise RuntimeError(
                f"App Store Connect {method} {path} returned "
                f"{error.code}: {details[:2_000]}"
            ) from error

        return json.loads(response_body) if response_body else {}


def query_path(resource: str, parameters: dict[str, str | int]) -> str:
    return f"{resource}?{urllib.parse.urlencode(parameters)}"


def find_app(client: AppStoreConnect, bundle_id: str) -> str:
    response = client.request(
        "GET",
        query_path("/v1/apps", {"filter[bundleId]": bundle_id, "limit": 1}),
    )
    apps = response.get("data", [])
    if len(apps) != 1:
        raise RuntimeError(f"Expected one App Store app for {bundle_id}, found {len(apps)}")
    return apps[0]["id"]


def wait_for_build(
    client: AppStoreConnect,
    app_id: str,
    build_number: str,
    timeout_seconds: int,
    poll_seconds: int,
) -> str:
    deadline = time.monotonic() + timeout_seconds
    last_status: str | None = None

    while time.monotonic() < deadline:
        response = client.request(
            "GET",
            query_path(
                "/v1/builds",
                {
                    "filter[app]": app_id,
                    "filter[version]": build_number,
                    "fields[builds]": "version,processingState,uploadedDate",
                    "sort": "-uploadedDate",
                    "limit": 1,
                },
            ),
        )
        builds = response.get("data", [])
        if not builds:
            status = "not visible yet"
        else:
            build = builds[0]
            status = build.get("attributes", {}).get("processingState", "UNKNOWN")
            if status == "VALID":
                print(f"Build {build_number} is processed (id {build['id']})")
                return build["id"]
            if status in TERMINAL_FAILURE_STATES:
                raise RuntimeError(f"Build {build_number} processing ended as {status}")

        if status != last_status:
            print(f"Waiting for build {build_number}: {status}", flush=True)
            last_status = status
        time.sleep(poll_seconds)

    raise TimeoutError(
        f"Build {build_number} was not ready after {timeout_seconds} seconds"
    )


def internal_groups(client: AppStoreConnect, app_id: str) -> list[dict[str, Any]]:
    response = client.request(
        "GET",
        query_path(
            "/v1/betaGroups",
            {
                "filter[app]": app_id,
                "filter[isInternalGroup]": "true",
                "fields[betaGroups]": "name,isInternalGroup,hasAccessToAllBuilds",
                "limit": 200,
            },
        ),
    )
    groups = [
        group
        for group in response.get("data", [])
        if group.get("attributes", {}).get("isInternalGroup") is True
    ]
    if not groups:
        raise RuntimeError("No internal TestFlight groups exist for this app")
    return groups


def group_has_build(
    client: AppStoreConnect,
    group_id: str,
    build_id: str,
) -> bool:
    response = client.request(
        "GET",
        query_path(
            f"/v1/betaGroups/{group_id}/relationships/builds",
            {"limit": 200},
        ),
    )
    return any(item.get("id") == build_id for item in response.get("data", []))


def assign_build(
    client: AppStoreConnect,
    group: dict[str, Any],
    build_id: str,
) -> None:
    group_id = group["id"]
    attributes = group.get("attributes", {})
    group_name = attributes.get("name", group_id)
    # An internal group with access to all builds gets every processed build
    # automatically, and App Store Connect rejects a manual assignment with
    # 422 "Cannot add internal group to a build" — so there is nothing to do.
    if attributes.get("hasAccessToAllBuilds") is True:
        print(f"Internal group has access to all builds (auto): {group_name}")
        return
    if group_has_build(client, group_id, build_id):
        print(f"Build is already available to internal group: {group_name}")
        return

    try:
        client.request(
            "POST",
            f"/v1/betaGroups/{group_id}/relationships/builds",
            {"data": [{"type": "builds", "id": build_id}]},
        )
    except RuntimeError as error:
        # Defensive: some tenants report hasAccessToAllBuilds lazily; the 422
        # for an auto-access internal group still means "already distributed".
        if "Cannot add internal group to a build" in str(error):
            print(
                "Internal group auto-distributes builds; manual assignment "
                f"not needed: {group_name}"
            )
            return
        raise
    print(f"Made build available to internal group: {group_name}")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--build-number", required=True)
    parser.add_argument("--timeout-seconds", type=int, default=45 * 60)
    parser.add_argument("--poll-seconds", type=int, default=20)
    return parser.parse_args()


def required_environment(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        raise RuntimeError(f"Missing required environment variable: {name}")
    return value


def main() -> int:
    args = parse_args()
    client = AppStoreConnect(
        key_id=required_environment("ASC_KEY_ID"),
        issuer_id=required_environment("ASC_ISSUER_ID"),
        key_path=Path(required_environment("ASC_KEY_PATH")),
    )
    app_id = find_app(client, args.bundle_id)
    build_id = wait_for_build(
        client,
        app_id,
        args.build_number,
        args.timeout_seconds,
        args.poll_seconds,
    )
    groups = internal_groups(client, app_id)
    for group in groups:
        assign_build(client, group, build_id)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print(f"TestFlight distribution failed: {error}", file=sys.stderr)
        sys.exit(1)
