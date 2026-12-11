#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only: show App Store Connect users, beta testers and groups for diagnosing internal-tester assignment."""
import argparse, json, os, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from distribute_testflight import AppStoreConnect, find_app, query_path

ap = argparse.ArgumentParser()
ap.add_argument("--bundle-id", required=True)
ap.add_argument("--email")
a = ap.parse_args()
c = AppStoreConnect(os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"], Path(os.environ["ASC_KEY_PATH"]))

def show(title, path):
    print(f"== {title}: {path}")
    try:
        print(json.dumps(c.request("GET", path), indent=1)[:6000])
    except Exception as e:
        print("ERR", str(e)[:1500])

app = find_app(c, a.bundle_id)
show("users (all)", query_path("/v1/users", {"fields[users]": "username,firstName,lastName,roles,allAppsVisible,provisioningAllowed", "limit": 200}))
if a.email:
    show("betaTesters by email", query_path("/v1/betaTesters", {"filter[email]": a.email, "include": "betaGroups,apps", "limit": 5}))
show("groups", query_path("/v1/betaGroups", {"filter[app]": app, "limit": 50}))
show("app users", query_path(f"/v1/apps/{app}/betaTesters", {"limit": 50}))
