#!/bin/bash
# Signs Player's ready-made Siri shortcuts on a Mac (iOS only imports signed shortcut files).
# Needs macOS 12 or newer, signed into iCloud. Run in Terminal:
#   curl -sL https://raw.githubusercontent.com/DSOGH/player/ios-app/ios/tools/sign_shortcuts.sh | bash
# The signed files land in "Player Shortcuts" on your Desktop. Then either:
#   - AirDrop them to your iPhone and tap each one to add it, or
#   - upload them to the repo's ios/Shortcuts folder on GitHub, so Player's "Add all to Shortcuts" button has them.
set -e
src="https://github.com/DSOGH/player/releases/download/ios-latest/Player-Shortcuts-unsigned.zip"
work=$(mktemp -d)
out="$HOME/Desktop/Player Shortcuts"
mkdir -p "$out"
echo "Downloading the shortcuts…"
curl -sfL -o "$work/s.zip" "$src"
unzip -q "$work/s.zip" -d "$work/in"
ok=0
for f in "$work"/in/*.shortcut; do
  n=$(basename "$f")
  if shortcuts sign --mode anyone --input "$f" --output "$out/$n"; then
    echo "  signed: ${n%.shortcut}"
    ok=$((ok + 1))
  else
    echo "  could not sign: ${n%.shortcut} (is this Mac signed into iCloud?)"
  fi
done
rm -rf "$work"
echo "Done: $ok signed, in \"$out\"."
open "$out"
