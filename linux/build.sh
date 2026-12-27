#!/usr/bin/env bash
# Builds EOSLink.ipa. Needs no sign-in. Run from anywhere.
set -euo pipefail
cd "$(dirname "$0")/.."
xtool dev build --ipa 2>&1 | tee build-log.txt
echo
echo "IPA file(s):"
find . -name '*.ipa' -newer Package.swift -print
echo "If it failed, send build-log.txt."
