#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Read-only: list TestFlight crash submissions / diagnostics for an app and print crash logs."""
import argparse, json, os, sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
from distribute_testflight import AppStoreConnect, find_app, query_path

ap = argparse.ArgumentParser()
ap.add_argument("--bundle-id", required=True)
a = ap.parse_args()
c = AppStoreConnect(os.environ["ASC_KEY_ID"], os.environ["ASC_ISSUER_ID"], Path(os.environ["ASC_KEY_PATH"]))

def get(path):
    try:
        return c.request("GET", path)
    except Exception as e:
        print("ERR", str(e)[:800])
        return {}

app = find_app(c, a.bundle_id)
print("app", app)
r = get(query_path(f"/v1/apps/{app}/betaFeedbackCrashSubmissions", {"limit": 50, "sort": "-createdDate",
        "fields[betaFeedbackCrashSubmissions]": "createdDate,comment,buildBundleId,deviceModel,osVersion,appPlatform,deviceFamily,architecture,locale,timeZone,connectionType,batteryPercentage,appUptimeInMilliseconds,diskBytesAvailable,diskBytesTotal,screenWidthInPoints,screenHeightInPoints,pairedAppleWatch,build"}))
subs = r.get("data", [])
print("crash submissions:", len(subs))
for s in subs[:5]:
    print(json.dumps(s["attributes"], indent=1))
    log = get(f"/v1/betaFeedbackCrashSubmissions/{s['id']}/crashLog")
    text = log.get("data", {}).get("attributes", {}).get("logText")
    print("=== CRASH LOG", s["id"])
    print(text if text else json.dumps(log)[:500])
r = get(query_path(f"/v1/apps/{app}/betaFeedbackScreenshotSubmissions", {"limit": 10}))
print("screenshot feedback:", len(r.get("data", [])))
builds = get(query_path("/v1/builds", {"filter[app]": app, "sort": "-uploadedDate", "limit": 10, "fields[builds]": "version,processingState,uploadedDate"})).get("data", [])
for b in builds:
    print("build", b["attributes"]["version"], b["attributes"]["processingState"], b["id"])
    sigs = get(query_path(f"/v1/builds/{b['id']}/diagnosticSignatures", {"limit": 20, "filter[diagnosticType]": "HANGS,DISK_WRITES,LAUNCHES"}))
    print("  diagnostic signatures:", len(sigs.get("data", [])))
