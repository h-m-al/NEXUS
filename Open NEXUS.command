#!/bin/bash
# Double-click on a Mac after extracting the full ZIP. Does not modify the source tree.
set -eu
umask 077
cd "$(dirname "$0")"
echo "NEXUS  |  Release 21 hosted testing"
echo "Close older NEXUS projects first. Only use the team’s approved Hosted.xcconfig."
stop() { printf '\n%s\n' "$1"; read -r -p "Press Return to close. " unused || true; exit 1; }
[ "$(uname -s)" = Darwin ] || stop "Open this launcher on a Mac."
[ "$(uname -m)" = arm64 ] || stop "Use an Apple silicon Mac."
# prepare_cloud.py checks the selected full Xcode with the same policy as verification.
echo "Use Xcode 26.6 or 27 under Settings > Locations."
command -v python3 >/dev/null || stop "Python 3.10 or later is required."
python3 -I -B -c 'import sys; sys.exit(sys.version_info < (3,10))' || stop "Select Python 3.10 or later."
CONFIG="$HOME/NEXUS-Private/Hosted.xcconfig"
INPUT="$CONFIG"
if [ ! -f "$CONFIG" ]; then
  echo "Choose the separate Hosted.xcconfig from Mohammed. Cancel if you don't have it."
  INPUT="$(/usr/bin/osascript -e 'POSIX path of (choose file with prompt "Choose the private Hosted.xcconfig for NEXUS")')" || stop "No configuration selected. You can retry later."
fi
[ -f "$INPUT" ] && [ ! -L "$INPUT" ] && [ "$(basename "$INPUT")" = Hosted.xcconfig ] || stop "Choose the original Hosted.xcconfig."
[ "$(stat -f %z "$INPUT")" -le 8192 ] || stop "Unexpected configuration file size."
case "$INPUT" in "$PWD"/*) stop "Keep Hosted.xcconfig outside the source folder." ;; esac
STAGE="$(mktemp -d "$HOME/.nexus-input.XXXXXXXX")"
CONFIG="$STAGE/Hosted.xcconfig"
trap 'rm -f "$STAGE/Hosted.xcconfig"; rmdir "$STAGE"' EXIT
cat "$INPUT" > "$CONFIG"
python3 -E -s -B prepare_cloud.py open --config "$CONFIG" || stop "Check the full ZIP was extracted. Use the original team configuration and see START-HERE.md."
echo "If you see Local Firebase emulator, you opened the wrong copy. Return to the newly opened Xcode window."
read -r -p "Press Return to close this helper. The Xcode project stays open. " unused || true
