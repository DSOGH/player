#!/bin/bash
# Signs Player's ready-made Siri shortcuts on a Mac (iOS only imports signed ones) and sends them straight back to
# the iPhone that asked. Player shows the exact command (with its private code) in Settings › Siri & Shortcuts:
#   curl -sL https://raw.githubusercontent.com/DSOGH/player/ios-app/ios/tools/sign_shortcuts.sh | bash -s CODE
# Needs macOS 12 or newer, signed into iCloud. Nothing else: no accounts, no files to move.
# Without a code, the signed files are saved in "Player Shortcuts" on the Desktop instead.
set -e
code="$1"
relay="https://ntfy.sh"
src="https://github.com/DSOGH/player/releases/download/ios-latest/Player-Shortcuts-unsigned.zip"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Player shortcuts"
echo "1/3 Downloading…"
curl -sfL -o "$work/s.zip" "$src" || { echo "Couldn't download them. Check the internet connection."; exit 1; }
unzip -q "$work/s.zip" -d "$work/in"
mkdir -p "$work/out"

echo "2/3 Signing…"
ok=0
for f in "$work"/in/*.shortcut; do
  n=$(basename "$f")
  if shortcuts sign --mode anyone --input "$f" --output "$work/out/$n" 2>/dev/null && [ -s "$work/out/$n" ]; then
    echo "    ✓ ${n%.shortcut}"; ok=$((ok + 1))
  else
    rm -f "$work/out/$n"
    echo "    ✗ ${n%.shortcut}"
  fi
done
if [ "$ok" = 0 ]; then
  echo "Nothing could be signed. This Mac has to be signed into iCloud (System Settings › your name), then run it again."
  exit 1
fi

if [ -z "$code" ]; then
  out="$HOME/Desktop/Player Shortcuts"
  mkdir -p "$out" && cp "$work"/out/*.shortcut "$out/"
  echo "3/3 Saved $ok shortcuts in \"$out\"."
  open "$out"
  exit 0
fi

echo "3/3 Sending them to the iPhone…"
for f in "$work"/out/*.shortcut; do
  n=$(basename "$f")
  printf '%s\t%s\n' "${n%.shortcut}" "$(base64 < "$f" | tr -d '\n')"
done > "$work/bundle.txt"
if curl -sf -o /dev/null -T "$work/bundle.txt" -H "Filename: shortcuts.txt" "$relay/plyr_sc_$code"; then
  echo "Done! $ok shortcuts sent. On the iPhone, open Player › Settings › Siri & Shortcuts and tap Add all."
else
  echo "Couldn't send them (the relay may be busy). Run the same command again in a minute."
  exit 1
fi
