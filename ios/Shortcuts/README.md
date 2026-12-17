# Signed Siri shortcuts

`ios/tools/sign_shortcuts.sh`, run on a Mac signed into iCloud, puts `signed.zip` here (signed `.shortcut` files also work).
Each build puts them inside Player, and Settings › Siri & Shortcuts shows an "Add all to Shortcuts" button.

Names must match the ones in `ios/tools/make_shortcuts.py` (e.g. `DJ time.shortcut`).
A signed shortcut may carry details of the iCloud account that signed it, and this repo is public.
