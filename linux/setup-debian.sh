#!/usr/bin/env bash
# One-time setup on Debian 13 (trixie): Swift, usbmuxd, xtool.
# Everything is downloaded from its official source (swift.org, Debian, GitHub).
# Creates no accounts. Asks for your Linux password (sudo) only.
set -euo pipefail

echo "== 1/3 Debian packages (asks for your Linux password)"
sudo apt-get update
sudo apt-get install -y curl ca-certificates unzip usbmuxd libimobiledevice-utils \
  binutils git gnupg2 libc6-dev libcurl4-openssl-dev libedit2 libpython3-dev \
  libsqlite3-0 libxml2-dev libncurses-dev libz3-dev pkg-config tzdata zlib1g-dev \
  libgcc-14-dev libstdc++-14-dev
# xtool is an AppImage, which needs FUSE 2 (package name changed in trixie).
sudo apt-get install -y libfuse2t64 || sudo apt-get install -y libfuse2

echo "== 2/3 Swift (via swiftly, from swift.org)"
if ! command -v swift >/dev/null; then
  tmp=$(mktemp -d); cd "$tmp"
  curl -fLO "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz"
  tar zxf "swiftly-$(uname -m).tar.gz"
  # If it says Debian 13 is not recognised and offers a list, pick Debian 12.
  ./swiftly init --quiet-shell-followup
  . "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
  hash -r
  cd - >/dev/null
fi
swift --version

echo "== 3/3 xtool (from github.com/xtool-org/xtool releases)"
if ! command -v xtool >/dev/null; then
  curl -fL "https://github.com/xtool-org/xtool/releases/latest/download/xtool-$(uname -m).AppImage" -o /tmp/xtool
  chmod +x /tmp/xtool
  sudo mv /tmp/xtool /usr/local/bin/xtool
fi
xtool --help | head -n 3

cat <<'MSG'

Setup done. Next (see LINUX-STEPS.md):
  1. Open a NEW terminal (so Swift is on PATH).
  2. Download Xcode 27.1 (Xcode.xip) in a browser from
     https://developer.apple.com/download/all/?q=Xcode  (sign in with your existing Apple ID)
  3. Run:  xtool setup      choose "1: Password", type your Apple ID yourself,
     then give the path to the .xip.
  4. Run:  ./linux/build.sh   (from the ios-app folder)
MSG
