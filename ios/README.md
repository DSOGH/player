# Player for iOS

A native iPhone version of Player: sign in with Plex, and the DJ mixes your library like a real DJ.

## Install (sideload)

1. Download **Player.ipa** from the [`ios-latest` release](https://github.com/DSOGH/player/releases/tag/ios-latest). Every push to the `ios-app` branch builds a new one.
2. Install it with AltStore / SideStore / Sideloadly. They sign it with your Apple ID, so no developer account is needed.
3. Open **Player**, tap **Sign in with Plex**, and approve the device.

## The DJ

The two-deck engine (`Audio/MixEngine.swift`) gives each song a player, tempo control (pitch kept), a 3-band EQ, high- and low-pass filters, an echo and a fader. Every song is analysed on the phone (`Audio/Analyzer.swift`): tempo and beat grid with bar lines, Camelot key, loudness, silence, fade-outs, outros and drops.

For each pair of songs the planner (`Audio/MixPlanner.swift`) scores every exit and entry point and picks one of these moves:

| Move | When |
| --- | --- |
| **Blend** (16/32 beats) | Tempos within the limit (default 8%). The next song is tempo-matched and phrase-aligned, its bass held back, and the basses swap on the bar halfway through while the old song fades out under a rising high-pass. A live beat lock keeps the kicks together, and the next song then eases back to its own tempo. |
| **Fade under** | The song fades out on its own: the next one slides in underneath. |
| **Filter fade** | Tempos clash: low-pass out, high-pass in. |
| **Echo out** | A hard ending: the last beats ring out through a tempo-synced echo and the next song drops on the 1. |
| **Filter washout**, **Vinyl brake**, **Cut on the 1** | Club / Hype styles, now and then. |
| **Gapless** | Consecutive album tracks. |

DJ styles are **Auto**, **Smooth**, **Club** and **Hype**. **DJ Order** measures the upcoming songs and sorts the queue so tempos step smoothly, keys fit and the energy builds. The **DJ Booth** (waveform button) shows the next move, a countdown, tempos, keys and the plan step by step, with **Mix now** and **Try another move**.

**DJ voice** (optional, off by default): a radio-style DJ talks over the intro of the next song now and then, with the music ducked under it.

## Build

The GitHub Actions workflow `.github/workflows/ios.yml` generates the Xcode project with XcodeGen (`ios/project.yml`), builds without code signing and packages `Player.ipa`. To build on a Mac:

```bash
brew install xcodegen
cd ios && xcodegen generate && open Player.xcodeproj
```
