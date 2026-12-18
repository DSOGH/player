#!/usr/bin/env python3
"""Writes the sideloading source (AltStore / SideStore format, read by Feather, ESign and others too)
for the build that was just made. Usage:
  make_source.py <Player.app> <Player.ipa> <version> <build> <notes> <out.json>
"""
import datetime
import json
import os
import plistlib
import sys

app, ipa, version, build, notes, out = sys.argv[1:7]
repo = os.environ.get("GITHUB_REPOSITORY", "DSOGH/player")
base = f"https://github.com/{repo}/releases/download/ios-latest"

with open(os.path.join(app, "Info.plist"), "rb") as f:
    info = plistlib.load(f)

bundle = info.get("CFBundleIdentifier", "com.dsogh.player")
min_os = info.get("MinimumOSVersion", "17.0")
# what the app asks permission for, as the app itself words it
privacy = {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")}
size = os.path.getsize(ipa)
date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
icon = f"{base}/icon.png"
tint = "#FF2D55"
blurb = ("Your Plex music, mixed like a DJ: beat-matched blends, echo-outs and filter fades between every song, "
         "an AI DJ voice, offline downloads, friends, widgets, Siri, Car mode and CarPlay.")

source = {
    "name": "DSOGH Player",
    "identifier": "com.dsogh.player.source",
    "subtitle": "The DJ music player for Plex",
    "description": blurb,
    "iconURL": icon,
    "website": "https://dsogh.github.io/player/get/",
    "tintColor": tint,
    "featuredApps": [bundle],
    "apps": [
        {
            "name": "Player",
            "bundleIdentifier": bundle,
            "developerName": "DSOGH",
            "subtitle": "Your Plex music, mixed live",
            "localizedDescription": blurb,
            "iconURL": icon,
            "tintColor": tint,
            "category": "entertainment",
            "screenshotURLs": [],
            "versions": [
                {
                    "version": version,
                    "buildVersion": build,
                    "date": date,
                    "localizedDescription": notes,
                    "downloadURL": f"{base}/Player.ipa",
                    "size": size,
                    "minOSVersion": min_os,
                }
            ],
            "appPermissions": {"entitlements": ["com.apple.security.application-groups"], "privacy": privacy},
            # the same, for sideloading apps that read the older format
            "version": version,
            "versionDate": date,
            "versionDescription": notes,
            "downloadURL": f"{base}/Player.ipa",
            "size": size,
        }
    ],
    "news": [],
}

with open(out, "w") as f:
    json.dump(source, f, indent=2, ensure_ascii=False)
print(json.dumps(source, indent=2, ensure_ascii=False))
