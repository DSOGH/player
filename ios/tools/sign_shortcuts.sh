#!/bin/bash
# One command, on any Mac (macOS 12+) signed into iCloud:
#   curl -sL https://raw.githubusercontent.com/DSOGH/player/ios-app/ios/tools/sign_shortcuts.sh | bash
# It downloads Player's ready-made Siri shortcuts, signs them (iOS only imports signed ones) and puts them in the
# repo (ios/Shortcuts/signed.zip). That starts a new build; update Player in SideStore and use
# Settings › Siri & Shortcuts › Add all to Shortcuts.
# GitHub access: uses the GitHub CLI if it's logged in, otherwise asks once for a token
# (github.com/settings/personal-access-tokens/new → only the player repo → Contents: Read and write).
set -e
repo="DSOGH/player"
branch="ios-app"
src="https://github.com/$repo/releases/download/ios-latest/Player-Shortcuts-unsigned.zip"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "1/3 Downloading the shortcuts…"
curl -sfL -o "$work/s.zip" "$src" || { echo "Couldn't download them. Check the internet connection."; exit 1; }
unzip -q "$work/s.zip" -d "$work/in"
mkdir -p "$work/out"

echo "2/3 Signing…"
ok=0
for f in "$work"/in/*.shortcut; do
  n=$(basename "$f")
  if shortcuts sign --mode anyone --input "$f" --output "$work/out/$n" 2>/dev/null; then
    echo "    ✓ ${n%.shortcut}"; ok=$((ok + 1))
  else
    echo "    ✗ ${n%.shortcut}"
  fi
done
if [ "$ok" = 0 ]; then
  echo "Nothing could be signed. This Mac must be signed into iCloud (System Settings › your name)."
  exit 1
fi
(cd "$work/out" && zip -q ../signed.zip *.shortcut)

echo "3/3 Sending them to GitHub…"
token=""
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  token=$(gh auth token)
fi
if [ -z "$token" ]; then
  echo "    Paste a GitHub token (typing is hidden), then press Return."
  echo "    Make one at github.com/settings/personal-access-tokens/new: Repository access → Only select → player,"
  echo "    Permissions → Contents: Read and write."
  read -rsp "    Token: " token < /dev/tty; echo
fi
api="https://api.github.com/repos/$repo/contents/ios/Shortcuts/signed.zip"
auth=(-H "Authorization: Bearer $token" -H "Accept: application/vnd.github+json")
sha=$(curl -s "${auth[@]}" "$api?ref=$branch" | grep -o '"sha": *"[0-9a-f]*"' | head -1 | grep -o '[0-9a-f]\{40\}' || true)
body="$work/body.json"
printf '{"message":"Add signed Siri shortcuts","branch":"%s","content":"%s"%s}' \
  "$branch" "$(base64 < "$work/signed.zip" | tr -d '\n')" "${sha:+,\"sha\":\"$sha\"}" > "$body"
code=$(curl -s -o "$work/resp" -w '%{http_code}' -X PUT "${auth[@]}" "$api" --data-binary "@$body")
if [ "$code" = 200 ] || [ "$code" = 201 ]; then
  echo "Done! $ok shortcuts are in the repo and a new Player build has started (about 15 minutes)."
  echo "Then update Player in SideStore and tap Settings › Siri & Shortcuts › Add all to Shortcuts."
else
  echo "GitHub said no (HTTP $code). Check the token can write to the player repo's contents."
  exit 1
fi
