# Contributing

Unkernel iOS is a private repository owned by Jarobe Labs / Patrick Shuff while
it is on TestFlight. It goes public before the App Store release, so write
everything as if it will be read by strangers.

Related: [README](../README.md) · [Releasing](RELEASING.md) · [Architecture](ARCHITECTURE.md)

## How work is tracked

- **Linear**, team `JAR`. Unkernel issues are titled `Unkernel iOS: …`. Issues
  JAR-317 to JAR-342 cover the work so far (list in the README).
- **Faqtory** is the automated agent pipeline that picks up Linear tickets,
  implements them on a `faqtory/JAR-<n>` branch, opens a pull request titled
  `[JAR-<n>] Unkernel iOS: …`, and merges when CI is green. Work that was landed
  by hand used `land/JAR-<n>` branches. By the owner's standing rule, code
  changes are normally queued as Linear issues rather than written directly on
  the Mac mini, and nobody merges to `main` outside that flow unless the owner
  says so.
- Commits and PR titles start with the Linear id, for example
  `JAR-317: Memory: boot-time kills step down at once …`.

## Merging has a cost

Every merge to `main` runs `publish`: it archives, signs and uploads a TestFlight
build whose number is the commit count. Do not merge half-finished work, and
expect docs-only merges to produce a build too. CI never submits to App Review.

## Ground rules

- **No secrets in the repo, logs or PR text.** Secrets are GitHub Actions
  secrets, named in [RELEASING.md](RELEASING.md) and [TELEMETRY.md](TELEMETRY.md).
  Do not commit a Sentry DSN, an App Store Connect key or a certificate.
- **License headers.** Every Swift, TypeScript, Python and shell source you add
  starts with `SPDX-License-Identifier: GPL-2.0-or-later`. Generated and vendored
  output (`App/Web/`, `App/Resources/Licenses/`) carries none.
- **Privacy label stays true.** If you add anything that collects or sends data,
  change `App/PrivacyInfo.xcprivacy`, its unit test, `Telemetry.swift` and the
  App Store Connect App Privacy answers together ([TELEMETRY.md](TELEMETRY.md)).
- **Do not feed terminal content to telemetry.** Scrollback, xterm serialize
  output, keystrokes, the Log view and `/data` must never reach Sentry or any
  other service automatically.
- **Core logic is pure.** Anything testable (memory policy, link policy,
  recovery, HTTP ranges, settings) lives in `App/Sources/Core/` with no UIKit
  or Sentry import, and gets a test in `Tests/UnkernelTests/`.
- **Do not change the bundled web build by hand.** Edit `web/src/`, run
  `Scripts/build-web.sh`, commit `App/Web/` and `App/Resources/Licenses/`
  together (CI checks `App/Web/SHA256SUMS`).
- **iOS 27 only features.** Do not assume JSPI in unit or UI tests: the simulator
  on the CI runner has no JSPI, which is why UI tests use the DEBUG
  `-UKForceTerminal YES` terminal-only mode.

## Before you open a PR

```sh
brew install xcodegen
Scripts/fetch-distros.sh
xcodegen generate
xcodebuild test -project Unkernel.xcodeproj -scheme Unkernel \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
python3 -m unittest discover -s Scripts -p 'test_*.py'
(cd web && npm ci && npm test)      # web unit tests; not run in CI
```

Fork PRs cannot run on the self-hosted runners. The Mac mini runs the Xcode
and Python tests on pushes to `main` and manual dispatches. Run the checks
locally before opening a PR.

## Documentation

Docs live in `README.md` and `docs/`. When behaviour changes, update the
matching file in the same PR. Say what was measured and where (Node, simulator,
device) and say what was not measured; the memory notes are a good model.
Never write a secret value in a doc.

| File | Covers |
| --- | --- |
| `README.md` | Overview, features, build, test, CI summary, troubleshooting |
| `docs/ARCHITECTURE.md` | Web view, scheme handler, bridge, network, UI, distributions, rotation crash |
| `docs/MEMORY.md` | Guest RAM measurements, tiers, jetsam recovery |
| `docs/RELEASING.md` | Versions, CI, TestFlight, web bundle, screenshots |
| `docs/TELEMETRY.md` | Sentry, shake-to-report, privacy label, planned PostHog |
| `docs/LICENSING.md` | GPL-2.0-or-later, bundled components, App Store permission |
| `docs/APP_STORE.md` | App Store readiness, open decisions, review risks |
| `docs/pre-public-checklist.md` | What must be settled before the repo goes public |
