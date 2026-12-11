#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Shared-runner keychain helpers for the TestFlight workflow.
#
# Several self-hosted runners share one macOS user, so other repos' jobs rewrite
# the user keychain search list / default keychain while ours is signing, which
# shows up as "no identity found" or "errSecInternalComponent". Usage:
#   Scripts/ci_keychain.sh assert   # unlock + partition list + search list + default
#   Scripts/ci_keychain.sh probe    # assert, then sign a throwaway binary; retries
# Needs CI_SIGNING_KEYCHAIN and CI_SIGNING_KEYCHAIN_PASS in the environment.
set -uo pipefail

: "${CI_SIGNING_KEYCHAIN:?}" "${CI_SIGNING_KEYCHAIN_PASS:?}"

assert_keychain() {
  security unlock-keychain -p "$CI_SIGNING_KEYCHAIN_PASS" "$CI_SIGNING_KEYCHAIN" || true
  security set-keychain-settings -lut 21600 "$CI_SIGNING_KEYCHAIN" || true
  security set-key-partition-list -S apple-tool:,apple: -k "$CI_SIGNING_KEYCHAIN_PASS" \
    "$CI_SIGNING_KEYCHAIN" >/dev/null 2>&1 || true
  # Ours first, login.keychain after it so chain building still finds
  # intermediates if our copy is somehow missing. codesign is always given
  # --keychain explicitly, so the login copy of the key is never picked.
  security list-keychains -d user -s "$CI_SIGNING_KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db" || true
  security default-keychain -d user -s "$CI_SIGNING_KEYCHAIN" || true
}

diagnostics() {
  echo "--- keychain diagnostics"
  security list-keychains -d user
  security default-keychain -d user
  security show-keychain-info "$CI_SIGNING_KEYCHAIN" 2>&1
  security find-identity -v -p codesigning "$CI_SIGNING_KEYCHAIN" 2>&1
  security find-certificate -a -c "Apple Worldwide Developer Relations" -Z "$CI_SIGNING_KEYCHAIN" 2>&1 \
    | grep -E "SHA-256|alis" || echo "no WWDR intermediate in CI keychain"
  echo "---"
}

probe() {
  local hash tmp
  hash="$(security find-identity -v -p codesigning "$CI_SIGNING_KEYCHAIN" | awk '/Apple Distribution/ {print $2; exit}')"
  [[ -n "$hash" ]] || { echo "::error::no Apple Distribution identity in $CI_SIGNING_KEYCHAIN"; diagnostics; return 1; }
  tmp="$(mktemp -d)"
  cp /usr/bin/true "$tmp/probe"
  local attempt
  for attempt in 1 2 3 4 5; do
    assert_keychain
    if codesign --force --sign "$hash" --keychain "$CI_SIGNING_KEYCHAIN" "$tmp/probe" 2>"$tmp/err"; then
      echo "signing probe ok (attempt $attempt)"
      rm -rf "$tmp"
      return 0
    fi
    echo "::warning::signing probe failed (attempt $attempt): $(tr '\n' ' ' <"$tmp/err")"
    diagnostics
    sleep $((attempt * 5))
  done
  rm -rf "$tmp"
  return 1
}

case "${1:-}" in
  assert) assert_keychain ;;
  probe) probe ;;
  *) echo "usage: $0 assert|probe" >&2; exit 2 ;;
esac
