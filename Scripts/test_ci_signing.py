#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for TestFlight publish signing helpers (no certs, no keychain, no network)."""

from __future__ import annotations

import plistlib
import unittest
from pathlib import Path

from ci_signing import (
    ASSOCIATED_DOMAINS_ENTITLEMENT,
    CAPABILITY_BY_ENTITLEMENT,
    FIRST_PARTY_BUNDLE_IDS,
    FIRST_PARTY_TARGETS,
    P12_SECRET,
    REPO,
    STALE_DEVELOPMENT_SERIAL,
    TEAM_ID,
    classify_signing_certificate,
    load_entitlements,
    normalize_serial,
    patch_first_party_signing,
    profile_entitlements,
    profile_problems,
    required_capabilities,
    verification_failure,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
APP_GROUPS_ENTITLEMENT = "com.apple.security.application-groups"


class CertificateClassificationTests(unittest.TestCase):
    def test_distribution_and_development(self) -> None:
        self.assertEqual(
            classify_signing_certificate(
                subject="subject=CN=Apple Distribution: JaroBe Labs (93ULHT2WRG)",
                serial="AA11",
            ),
            "distribution",
        )
        self.assertEqual(
            classify_signing_certificate(
                subject="subject=CN=iPhone Distribution: JaroBe Labs",
                serial="BB22",
            ),
            "distribution",
        )
        self.assertEqual(
            classify_signing_certificate(
                subject="subject=CN=Apple Development: Created via API",
                serial="CC33",
            ),
            "development",
        )
        self.assertEqual(
            classify_signing_certificate(
                subject="subject=CN=Apple Development: Created via API",
                serial=STALE_DEVELOPMENT_SERIAL,
            ),
            "stale-development",
        )

    def test_verification_requires_distribution(self) -> None:
        self.assertIsNone(verification_failure(["distribution"], ["AA11"]))
        self.assertIsNone(
            verification_failure(["development", "distribution"], ["CC33", "AA11"])
        )
        empty = verification_failure([], [])
        self.assertIsNotNone(empty)
        assert empty is not None
        self.assertIn(P12_SECRET, empty)

        stale = verification_failure(["stale-development"], [STALE_DEVELOPMENT_SERIAL])
        self.assertIsNotNone(stale)
        assert stale is not None
        self.assertIn(P12_SECRET, stale)
        self.assertIn(STALE_DEVELOPMENT_SERIAL, stale)
        self.assertIn(TEAM_ID, stale)
        self.assertIn("jarobelabs/unkernel-ios", stale)
        self.assertIn("will not delete", stale)

        development = verification_failure(["development"], ["CC33"])
        self.assertIsNotNone(development)
        assert development is not None
        self.assertIn("not Apple Distribution", development)
        self.assertIn("CC33", development)

    def test_serials_compare_regardless_of_format(self) -> None:
        self.assertEqual(normalize_serial("0a:1B:2c"), normalize_serial("A1B2C"))


class TargetTests(unittest.TestCase):
    def test_only_the_unkernel_app_is_signed(self) -> None:
        self.assertEqual(REPO, "jarobelabs/unkernel-ios")
        self.assertEqual(FIRST_PARTY_BUNDLE_IDS, ("dev.jarobe.unkernel",))
        target, entitlements_path, portal_name = FIRST_PARTY_TARGETS["dev.jarobe.unkernel"]
        self.assertEqual(target, "Unkernel")
        self.assertEqual(portal_name, "Unkernel")
        self.assertIsNone(entitlements_path)


class EntitlementTests(unittest.TestCase):
    def test_repo_targets_need_no_capabilities(self) -> None:
        for bundle_id, (_, path, _) in FIRST_PARTY_TARGETS.items():
            entitlements = load_entitlements(REPO_ROOT / path if path else None)
            self.assertEqual(entitlements, {}, bundle_id)
            self.assertEqual(required_capabilities(entitlements), [], bundle_id)

    def test_app_groups_are_not_a_supported_capability(self) -> None:
        # The ASC API cannot create app groups, so CI never asks for them.
        self.assertNotIn(APP_GROUPS_ENTITLEMENT, CAPABILITY_BY_ENTITLEMENT)
        self.assertEqual(
            required_capabilities({APP_GROUPS_ENTITLEMENT: ["group.dev.jarobe.unkernel"]}),
            [],
        )

    def test_associated_domains_capability(self) -> None:
        self.assertEqual(
            required_capabilities({ASSOCIATED_DOMAINS_ENTITLEMENT: ["applinks:example.net"]}),
            ["ASSOCIATED_DOMAINS"],
        )

    def test_profile_problems(self) -> None:
        self.assertEqual(profile_problems({}, {}), [])
        wanted = {ASSOCIATED_DOMAINS_ENTITLEMENT: ["applinks:example.net"]}
        self.assertEqual(profile_problems({ASSOCIATED_DOMAINS_ENTITLEMENT: "*"}, wanted), [])
        self.assertEqual(profile_problems({}, wanted), ["missing Associated Domains"])

    def test_profile_entitlements_from_cms_envelope(self) -> None:
        granted = {"application-identifier": "93ULHT2WRG.dev.jarobe.unkernel"}
        plist = plistlib.dumps({"Name": "CI", "Entitlements": granted})
        content = b"\x30\x82\x01binary-cms-header" + plist + b"\x00signature"
        self.assertEqual(profile_entitlements(content), granted)
        with self.assertRaises(ValueError):
            profile_entitlements(b"not a profile")


PBXPROJ = """// !$*UTF8*$!
{
	objects = {
		A1 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = 93ULHT2WRG;
				PRODUCT_BUNDLE_IDENTIFIER = dev.jarobe.unkernel;
				"CODE_SIGN_IDENTITY[sdk=iphoneos*]" = "Apple Development";
			};
			name = Release;
		};
		A2 /* Debug */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				PRODUCT_BUNDLE_IDENTIFIER = "dev.jarobe.unkernel";
			};
			name = Debug;
		};
		T1 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				PRODUCT_BUNDLE_IDENTIFIER = dev.jarobe.unkernel.tests;
			};
			name = Release;
		};
		P1 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CODE_SIGN_STYLE = Automatic;
				DEVELOPMENT_TEAM = 93ULHT2WRG;
			};
			name = Release;
		};
		X1 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = SomePackage_Resources;
			};
			name = Release;
		};
	};
}
"""

PROFILES = {
    "dev.jarobe.unkernel": {
        "name": "CI App Store dev.jarobe.unkernel",
        "uuid": "11111111-1111-1111-1111-111111111111",
    },
}


class PbxprojPatchTests(unittest.TestCase):
    def test_patches_only_first_party_release_configs(self) -> None:
        patched, bundles = patch_first_party_signing(PBXPROJ, PROFILES)
        self.assertEqual(bundles, ["dev.jarobe.unkernel"])
        self.assertIn('CODE_SIGN_IDENTITY = "Apple Distribution";', patched)
        self.assertIn(
            'PROVISIONING_PROFILE_SPECIFIER = "CI App Store dev.jarobe.unkernel";',
            patched,
        )
        self.assertIn(
            "PROVISIONING_PROFILE = 11111111-1111-1111-1111-111111111111;",
            patched,
        )
        self.assertIn("CODE_SIGN_STYLE = Manual;", patched)
        self.assertNotIn('"CODE_SIGN_IDENTITY[sdk=iphoneos*]"', patched)

        # Debug first-party, test bundle, project-level and SPM stay Automatic / unsigned.
        debug_block = patched.split("A2 /* Debug */")[1].split("T1 /* Release */")[0]
        self.assertIn("CODE_SIGN_STYLE = Automatic;", debug_block)
        self.assertNotIn("Apple Distribution", debug_block)

        tests_block = patched.split("T1 /* Release */")[1].split("P1 /* Release */")[0]
        self.assertIn("CODE_SIGN_STYLE = Automatic;", tests_block)
        self.assertNotIn("PROVISIONING_PROFILE_SPECIFIER", tests_block)

        project_block = patched.split("P1 /* Release */")[1].split("X1 /* Release */")[0]
        self.assertIn("CODE_SIGN_STYLE = Automatic;", project_block)
        self.assertNotIn("PROVISIONING_PROFILE_SPECIFIER", project_block)

        spm_block = patched.split("X1 /* Release */")[1]
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER = SomePackage_Resources;", spm_block)
        self.assertNotIn("Apple Distribution", spm_block)
        self.assertNotIn("PROVISIONING_PROFILE_SPECIFIER", spm_block)

    def test_missing_profile_or_target_fails(self) -> None:
        with self.assertRaises(ValueError) as missing_map:
            patch_first_party_signing(PBXPROJ, {})
        self.assertIn("dev.jarobe.unkernel", str(missing_map.exception))

        renamed = PBXPROJ.replace(
            "PRODUCT_BUNDLE_IDENTIFIER = dev.jarobe.unkernel;",
            "PRODUCT_BUNDLE_IDENTIFIER = dev.jarobe.other;",
        )
        with self.assertRaises(ValueError) as missing_target:
            patch_first_party_signing(renamed, PROFILES)
        self.assertIn("dev.jarobe.unkernel", str(missing_target.exception))

    def test_generated_project_release_config_is_patchable(self) -> None:
        project = REPO_ROOT / "Unkernel.xcodeproj" / "project.pbxproj"
        if not project.is_file():
            self.skipTest("run `xcodegen generate` first")
        patched, bundles = patch_first_party_signing(project.read_text(), PROFILES)
        self.assertEqual(bundles, ["dev.jarobe.unkernel"])
        self.assertEqual(patched.count("CODE_SIGN_STYLE = Manual;"), 1)


if __name__ == "__main__":
    raise SystemExit(unittest.main())
