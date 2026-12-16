# Before the repository goes public

Findings from JAR-326 (GPL compliance), 2026-12-10. Items marked **open**
must be settled before the visibility switch. That switch must also come
before the first App Store release, because the written offer and the README
point to this repository as the app's source.

## Decisions left to Patrick

- **Visibility switch date:** TBD. This is Patrick's decision, and it must come
  before the App Store release. **Open.**
- **Source-offer contact address:** `shuff@jarobe.dev` for now. It is already
  public through commit metadata. To use a role address instead (for example
  `source@jarobe.dev`), change it in `SOURCE-OFFER.md` (and its bundled copy) and
  in `SourceOffer.contactEmail` (`App/Sources/Core/PackageManifest.swift`). A
  unit test keeps the two in step. **Open.**
- **Custom App Store Connect EULA:** not done. See README › Licensing ›
  App Store distribution. **Open.**

## Package manifests

- **Open:** `App/Resources/Licenses/debian-13-packages.tsv` and
  `alpine-3.24-packages.tsv` are not generated yet. None of the three JAR-326
  sessions was permitted to install erofs-utils (`brew install`), run Docker
  or Python, or download `debian.erofs` (the third session retried each of
  these, and each was refused). On a normal machine, run
  `Scripts/fetch-distros.sh && brew install erofs-utils && bash Scripts/gen-manifests.sh`
  (see README › Rebuilding the web bundle) and commit both TSVs. Until then
  the app shows "Package list missing from this build", and two tests fail on
  purpose.
- `xcodebuild test -only-testing:UnkernelTests` (iPhone 17 Pro simulator,
  2026-12-10, re-run after `xcodegen generate` in the third session with the
  same result): 54 tests, 52 pass. The two failures are
  `testBundledManifestsAreCompleteAndMatchTheImages` and
  `testBundledManifestsContainBasePackages`, both "debian-13-packages.tsv
  missing". Every other test passes, including the license-text and
  source-offer tests. They should all pass once the TSVs are committed.
- If the generator exits 3, the Debian image is missing `/usr/share/doc/*/copyright`
  files. GPL-2.0 §1 requires the license to ship with the binaries, so raise it
  upstream with unkernel and don't paper over it.
- The unkernel release `v0.3.0-261208-e33fa0c` ships no package-list asset.
  Its assets are `alpine.erofs`, `debian.erofs`, `distros.json`, `page.json`,
  `THIRD-PARTY.md`, the kernel wasm variants, `unkernel.tgz` and the virgl and
  kwvk-naga modules. So the manifests come from the images.

## Copyright holders (needed for GPL-2.0-or-later and the App Store permission)

`git log --all --format='%an <%ae>' | sort | uniq -c` on 2026-12-10:

| Commits | Author |
| --- | --- |
| 17 | Patrick Shuff `<shuff@jarobe.dev>` |
| 1 | Cursor Agent `<cursoragent@cursor.com>` |

The Cursor Agent commit is `2900861` "Initial commit". It adds one line to
`README.md` (the repository title) and carries
`Co-authored-by: Patrick Shuff`. It holds no copyrightable code, and that line
has since been rewritten. Every other commit, author and committer alike, is
Patrick's. So Jarobe Labs / Patrick is the sole copyright holder of the
app's own code.

Three `web/src/*.ts` files were marked `SPDX-License-Identifier: MIT` before
JAR-326, and `web/package.json` still says `"license": "MIT"` (a private,
never-published package). The headers now say GPL-2.0-or-later. Because the
same holder relicenses them, nobody else's consent is needed. Code that
landed earlier under MIT stays usable under MIT by anyone who already has it.

Branches not yet merged (for example JAR-329's Sentry telemetry) add new
Swift files that need the same SPDX header when they land.

## CI: secrets

Audit of `.github/workflows/testflight.yml`, `asc-crashes.yml` and
`asc-inspect.yml`:

- No step echoes, `cat`s or `printf`s a secret to the log, and nothing runs
  with `set -x`. The ASC key check tests for the PEM marker without printing
  the value.
- `ASC_KEY_P8` is written with `umask 077` to `$RUNNER_TEMP/AuthKey.p8` and
  removed by an `if: always()` clean-up step in all three workflows.
- `APPLE_DISTRIBUTION_CERT_P12` is base64-decoded to
  `$RUNNER_TEMP/ci-signing.p12`. It is removed right after `security import`,
  and again in the clean-up step. The isolated keychain is deleted in the
  clean-up step.
- The keychain password is random per run (`openssl rand`). It is masked with
  `::add-mask::` before going into `$GITHUB_ENV`. `Scripts/ci_keychain.sh`
  passes it only as an argument and never prints it.
- Note: the publish job passes `--tester-email patrick@shuff.me` to
  `distribute_testflight.py`. That personal address becomes public with the
  repository. Move it to a repository variable or secret if that isn't wanted.
  **Open.**

## CI: self-hosted runner (blocker)

**Blocker.** Every job (`test`, `publish`, and the two manual ASC
workflows) runs on the org's self-hosted `mac-mini` runner. `test` triggers
on `pull_request`. The org convention is that public repositories must not use
that runner: in a public repo, a fork's pull request would run arbitrary code
on the Mac mini, which holds the org's signing keychain and runner credentials.

Options:

1. Move `test` to GitHub-hosted `macos-*` runners. Keep `publish` and the
   manual ASC workflows on the self-hosted runner, gated to `push` to `main`
   and `workflow_dispatch`. Neither can be triggered from a fork.
2. Keep everything self-hosted. Drop the `pull_request` trigger, run `test`
   only on `push`, and set "Require approval for all outside collaborators"
   for fork workflows.

**Recommendation: option 1.** Fork PRs still get CI, and only trusted events
reach the Mac mini. The cost is that GitHub-hosted macOS minutes are billed
for private repositories but free for public ones, and the hosted image's
Xcode and simulator versions must be pinned in the workflow, since the Mac
mini currently selects them on the machine. This PR leaves the change alone:
it needs a hosted-runner Xcode/iOS 27 simulator check, which is not trivial.

## Secrets in history

- `gitleaks detect --log-opts=--all` could not run in any JAR-326 session.
  Installing gitleaks was not permitted there. **Open: run it before the
  switch.**
- A manual sweep ran instead over `git log --all -p` (all 18 commits, every
  branch), excluding the binary `App/Web/` bundle. It searched for private-key
  PEM markers, AWS/GitHub/Slack/Google/OpenAI-style tokens, Sentry DSNs and
  `password`/`secret`/`token` assignments. It found no secrets. The hits were
  the workflows' secret *references* (`${{ secrets.… }}`), the PEM-marker
  check, the Sentry DSN read from a repository *variable* (JAR-329 branch),
  and the removed `scripts/mint-ci-signing-bundle.sh`. That script uses a
  throwaway literal password, `verifypass`, for a temporary verification
  keychain it deletes.
- The author email `shuff@jarobe.dev` is in every commit and becomes public
  with the repository.
