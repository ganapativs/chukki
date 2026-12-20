#!/bin/sh
# Installs or updates Chukki from the latest release:
#   curl -fsSL https://raw.githubusercontent.com/ganapativs/chukki/main/install.sh | sh
set -e
main() {
  from=https://github.com/ganapativs/chukki/releases/latest/download
  app=/Applications/Chukki.app
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || {
    echo "Chukki needs macOS 14 or later."; exit 1
  }
  pgrep -x Chukki >/dev/null && {
    echo "Chukki is open. Quit it, wait ten seconds, then run this again."; exit 1
  }
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cd "$tmp"
  echo "Downloading Chukki..."
  curl -fsSLO "$from/Chukki.zip"
  curl -fsSLO "$from/checksums.txt"
  grep ' Chukki.zip$' checksums.txt | shasum -a 256 -c - >/dev/null || {
    echo "The download is damaged. Nothing was installed."; exit 1
  }
  ditto -x -k Chukki.zip .
  codesign --verify --strict Chukki.app
  ditto Chukki.app "$app"
  echo "Installed Chukki $(defaults read "$app/Contents/Info" CFBundleShortVersionString). Open it with: open -a Chukki"
}
main
