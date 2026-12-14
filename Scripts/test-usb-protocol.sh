#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Compiles and runs the tests for the USB driver's protocol logic
# (Driver/Protocol) on the host, with AddressSanitizer and UBSan. Needs no
# DriverKit SDK, signing or device. CI runs this in the test job.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

xcrun clang++ -std=c++17 -g -Wall -Wextra -Werror \
  -fsanitize=address,undefined -fno-sanitize-recover=all \
  -I "$root/Driver/Protocol" \
  "$root/Tests/USBProtocolTests/main.cpp" -o "$out/usb-protocol-tests"

"$out/usb-protocol-tests"
