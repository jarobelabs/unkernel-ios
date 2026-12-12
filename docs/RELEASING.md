# Building, releasing and CI

Related: [Contributing](CONTRIBUTING.md) · [App Store](APP_STORE.md) · [Telemetry](TELEMETRY.md)

## Versions and build numbers

- Marketing version: `MARKETING_VERSION` in `project.yml` (`1.0.0`).
- Build number: **the commit count of `main`** (`git rev-list --count HEAD`),
  set by the `publish` job. `CURRENT_PROJECT_VERSION` in `project.yml` is only
  the local default (`1`). Because the number is a commit count, it goes up with
  every merge, including merges that skip TestFlight.
- Known builds: build 8 (the one that crashed on rotation, see
  [Architecture](ARCHITECTURE.md)); build 23 (1.0.0), which SWE confirmed was
  processed and available to Internal Testers; build 24 is the latest known.
  Check App Store Connect or the latest `main` commit count for the current one.

## Pipeline at a glance

1. A change lands on `main` by pull request (see [CONTRIBUTING.md](CONTRIBUTING.md)).
2. `test` runs on the self-hosted Mac mini on pushes to `main` and manual
   dispatches. Changes limited to `site/**`, `docs/**` or Markdown files skip
   the workflow.
3. On an eligible push to `main`, `publish` archives, signs, uploads to
   TestFlight. It adds the build to internal groups if `TESTFLIGHT_TESTER_EMAIL`
   is set. Manual runs can publish with `publish=true`.
4. Nothing is ever submitted to App Review by CI. Submission is a manual step
   that needs the owner's explicit yes.

## Workflow details (`.github/workflows/testflight.yml`)

`.github/workflows/testflight.yml` follows **textvault-ios**. Every job runs on
the org runner `[self-hosted, macOS, ARM64, mac-mini]`. The signing helpers
are in `Scripts/` (Python):

| Script | Role |
| --- | --- |
| `ci_signing.py` | Shared helpers and the target table: `dev.jarobe.unkernel` → target `Unkernel`, no entitlements, portal name "Unkernel"; `REPO = jarobelabs/unkernel-ios` |
| `verify_ci_signing_identity.py` | Fails early unless the imported p12 is Apple Distribution; exports its serial |
| `prepare_appstore_signing.py` | ASC API: **registers the bundle ID if missing**, enables needed capabilities (none), creates or reuses an `IOS_APP_STORE` profile for the CI cert, installs it, and writes the manual `exportOptions.plist` and signing map |
| `apply_ci_signing.py` | Patches only Unkernel's Release config in the generated pbxproj to Manual + Distribution + that profile (`project.yml` stays Automatic for local builds) |
| `distribute_testflight.py` | Waits for processing and adds the build to every internal TestFlight group |
| `test_ci_signing.py` | Unit tests (no certs, keychain or network): `python3 -m unittest discover -s Scripts -p 'test_*.py'` |

- **test** (pushes to `main` and manual dispatches; test jobs are serialised machine-wide
  through the `mac-mini-simulator` concurrency group): reclaim disk (the runner's disk is nearly full),
  run `Scripts/fetch-distros.sh` (debian.erofs) and `xcodegen generate`, verify
  the `App/Web` checksums (which include debian.erofs), run the signing-script
  unit tests, create a per-run "Unkernel CI …" simulator, and run
  `xcodebuild test` (unit tests plus the rotation UI test), then delete the
  simulator and `.build`.
- **publish** (push to `main`, or manual with `publish=true`):
  0. Run `Scripts/fetch-distros.sh` before `xcodegen generate`, so the archive bundles Debian.
  1. Write `ASC_KEY_P8`, the raw .p8 PEM text (not base64).
  2. Import `APPLE_DISTRIBUTION_CERT_P12` / `APPLE_DISTRIBUTION_CERT_PASSWORD`
     into an isolated keychain, and verify it is Apple Distribution.
  3. Run `prepare_appstore_signing.py`, then `apply_ci_signing.py`.
  4. Archive (Release). The build number is `git rev-list --count HEAD`, and
     `SENTRY_DSN` comes from the repo secret.
  5. Export with the generated manual exportOptions (`destination: upload`),
     which uploads to TestFlight.
  6. Run `distribute_testflight.py` using the `TESTFLIGHT_TESTER_EMAIL` repository
     variable. If it is empty, the distribution step is skipped.
  7. Clean up the key, keychain, venv and DerivedData.

Secrets used: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`,
`APPLE_DISTRIBUTION_CERT_P12`, `APPLE_DISTRIBUTION_CERT_PASSWORD`, and
`SENTRY_DSN`. `SENTRY_DSN` is a repo secret holding the DSN of Sentry project
`jarobe/unkernel-ios`, and only the archive step reads it. If it is unset,
the build still ships, with a warning, but crash reports and shake-to-report
are off (see [TELEMETRY.md](TELEMETRY.md)).

The app has no App Groups or other entitlements. The ASC API cannot create app
groups, so adding one would need a manual developer-portal step. The bundle ID
is registered automatically, but the App Store Connect *app record* for
`dev.jarobe.unkernel` (team `93ULHT2WRG`) must exist before the first upload.
The committed `exportOptions.plist` (the same as textvault's) is only for local
`-exportArchive`; CI uses the generated manual one.

## Runner notes

- The org-level self-hosted runner is registered on the Mac mini
  (`Patricks-Mac-mini`) with labels `self-hosted, macOS, ARM64, mac-mini` (the
  mini's other labels include `xcode`). Xcode is selected on the machine, and
  the workflow never runs `xcode-select`; it only prints the toolchain.
  Today the mini has **Xcode 26.6**, which is why the iOS 27 deployment-target
  change (PR 3, JAR-328) is blocked: it needs Xcode 27 installed side by side.
- **Concurrency.** `concurrency: ios-<branch>` with cancel-in-progress means one
  run per branch, and
  `mac-mini-simulator` serialises the simulator test jobs of this repo. A newer
  push cancels an older in-flight run, including a publishing one.
- **External-drive simulator hang.** See [Troubleshooting](../README.md#troubleshooting).
  CI copies the checkout to `~/Library/Caches/unkernel-ci/<run>-<attempt>` on
  the internal disk and runs `xcodebuild` from there, with
  `-collect-test-diagnostics never`.
- **One retry** only when the test runner fails to start ("timed out while
  preparing to run tests" / "never began executing tests"). Real test
  failures are never retried.
- **Disk.** The first step deletes old `Unkernel CI …` simulators, `.build`
  and stale `unkernel-ci` copies, because cancelled jobs cannot clean up.
- The manual `ASC crashes` and `ASC inspect` workflows (`asc-crashes.yml`,
  `asc-inspect.yml`) are read-only diagnostics (`workflow_dispatch`). They use
  the ASC API key and delete it afterwards.

## Public-repo caveat

Fork PRs cannot run on self-hosted runners. The workflows on the Mac mini
accept only pushes to `main` and manual dispatches. See
[pre-public-checklist.md](pre-public-checklist.md).

## Local build and the web bundle

### Rebuilding the web bundle

```sh
Scripts/build-web.sh     # Node 20+ and curl; then commit App/Web and App/Resources/Licenses
```

The script runs `npm ci` in `web/`, downloads `alpine.erofs`, `distros.json` and
`THIRD-PARTY.md` from the matching unkernel GitHub release, and checks every
download against a SHA-256 pinned in the script. It also checks the kernel wasm
from npm against a pinned SHA-256. It then bundles `src/main.ts` with esbuild
(ESM, so the SDK's `new URL("./unkernel.wasm", import.meta.url)` still resolves
next to `app.js`), copies the kernel and image, writes `build-info.json` and
`SHA256SUMS`, and refreshes the license texts (including the bundled copies of
`LICENSE` and `SOURCE-OFFER.md`). CI runs `shasum -c App/Web/SHA256SUMS` to
catch a half-committed build.

Last, if an `fsck.erofs` with zstd support is available, it runs `Scripts/gen-manifests.sh`, which
can also be run on its own:

```sh
brew install autoconf automake libtool pkgconf zstd   # once
Scripts/build-erofs-utils.sh       # once: fsck.erofs with zstd, into web/.cache/
Scripts/fetch-distros.sh           # debian.erofs must be present
bash Scripts/gen-manifests.sh      # then commit App/Resources/Licenses/*-packages.tsv
```

The images are zstd-compressed and Homebrew's `erofs-utils` is built without
zstd, hence the pinned source build. The script reads each image without booting
it (`fsck.erofs --extract` into a temporary directory). Debian rows come from
`var/lib/dpkg/status` plus each package's DEP-5 `usr/share/doc/<pkg>/copyright`,
with snapshot.debian.org and sources.debian.org links for the exact source
version. Alpine rows come from `lib/apk/db/installed` (name, version, license,
aports origin and commit). Each TSV's header records the image's SHA-256, and
`PackageManifestTests` fails if that no longer matches `build-info.json`, so a
manifest can't go stale when an image is bumped. A Debian package without a
copyright file in the image makes the script exit 3: GPL-2.0 §1 needs the
license to ship with the binaries, so that is an upstream image problem to
fix, not to hide.

To bump unkernel: change the version in `web/package.json`, run
`npm install --package-lock-only` in `web/`, then update `UNKERNEL_VERSION`,
`UNKERNEL_COMMIT` and the SHA-256 values in `Scripts/build-web.sh`.

Pinned versions (`App/Web/build-info.json`):

| Component | Version | SHA-256 |
| --- | --- | --- |
| unkernel (npm, SDK + kernel) | `0.3.0-261208-e33fa0c` (commit `e33fa0cd7c874eda0f3d586eb58832b14ccea7b1`) | `unkernel.wasm` `d22b3b9d…f1085e` |
| Debian image (default) | `debian-13.7-f690ed220a14dcec` (release `v0.3.0-261208-e33fa0c`), 77,791,232 bytes | `debian.erofs` `15c80aff…7cdf78` |
| Alpine image | `alpine-3.24.4-aec4c39d8fbadfdc` (release `v0.3.0-261208-e33fa0c`), 4,046,848 bytes | `alpine.erofs` `dc82c43f…f297046a` |
| @xterm/xterm, @xterm/addon-fit, @xterm/addon-serialize, @xterm/addon-web-links | 6.0.0, 0.11.0, 0.14.0, 0.12.0 | npm integrity in `web/package-lock.json` |

### App Store screenshots

```sh
Scripts/appstore-screenshots.sh                     # both devices, all scenes
Scripts/appstore-screenshots.sh --device ipad --scenes 5,9 --manual 09 --keep-sim
```

Needs **Xcode 27 with an iOS 27 simulator runtime**: the shots show a real
Debian boot, which needs JSPI. With an older Xcode or no iOS 27 runtime the
script exits before it creates or downloads anything. It runs
`Scripts/fetch-distros.sh` and `xcodegen generate`, then for each device creates a
fresh simulator ("Unkernel Screenshots …"): iPhone 17 Pro Max (6.9",
1320×2868) and iPad Pro 13-inch (M5) (13", 2064×2752). It sets the status bar
to 9:41 with a full battery, and runs the `AppStoreScreenshots` UI test. At
each scene the test writes a `.ready` marker. The script then takes the PNG with
`xcrun simctl io <udid> screenshot`, so the status bar override shows. On
exit, including failures and Ctrl-C, it clears the override and deletes the
simulators (`--keep-sim` keeps them). Finally it checks every PNG's pixel size.

| # | File | Scene |
| --- | --- | --- |
| 01 | `boot` | Debian shell after boot |
| 02 | `os-release` | `cat /etc/os-release && uname -a` |
| 03 | `htop` | `apt-get install htop`, then `htop` (network) |
| 04 | `ssh` | `ssh -V` via the command-not-found installer; never connects anywhere |
| 05 | `settings` | Settings: distribution, network, memory |
| 06 | `offline` | Network off, restart, a local command |
| 07 | `distro-chooser` | First-launch distro chooser: **skipped until JAR-318 lands** |
| 08 | `machines` | Machines list: **skipped until JAR-319 lands** |
| 09 | `ipad-split` | iPad only: landscape. Split View can't be scripted, so pass `--manual 09` and arrange Split View by hand when the script pauses |

Output is `appstore-screenshots/iphone-6.9/NN-name.png` and
`appstore-screenshots/ipad-13/NN-name.png`. The scenes type only guest
commands, with the default hostname and prompt: no credentials, hosts or host
paths. Without `UK_SHOT_DIR` the test class skips itself, so CI's
`xcodebuild test` is unchanged.
