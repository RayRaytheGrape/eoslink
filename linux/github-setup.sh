#!/usr/bin/env bash
# Puts this folder in a PRIVATE GitHub repo called "eoslink" and starts the build there.
# You sign in to GitHub yourself in the browser; this script never sees your password.
set -euo pipefail
cd "$(dirname "$0")/.."

command -v gh >/dev/null || { sudo apt-get update; sudo apt-get install -y gh git; }
gh auth status >/dev/null 2>&1 || gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git

if [ ! -d .git ]; then
  git init -q -b main
  git add -A
  # Placeholder author so no personal email goes into the history.
  git -c user.name="EOS Link" -c user.email="eoslink@users.noreply.github.com" \
      commit -q -m "EOS Link phase 1"
fi
gh repo view eoslink >/dev/null 2>&1 || gh repo create eoslink --private --source . --push
git push -q origin main 2>/dev/null || true

echo "Waiting for the build to start..."
sleep 15
gh run watch --exit-status "$(gh run list --limit 1 --json databaseId -q '.[0].databaseId')" || true
rm -rf ci-output
gh run download "$(gh run list --limit 1 --json databaseId -q '.[0].databaseId')" -D ci-output || true
echo
echo "Downloaded to ci-output/: EOSLink-unsigned.ipa if it built, and build-log.txt."
echo "If it failed, send ci-output/build-log/build-log.txt."
