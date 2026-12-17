# Signed Siri shortcuts

Put signed `.shortcut` files here (made by `ios/tools/sign_shortcuts.sh` on a Mac signed into iCloud).
Each build puts them inside Player, and Settings › Siri & Shortcuts shows an "Add all to Shortcuts" button.

Names must match the ones in `ios/tools/make_shortcuts.py` (e.g. `DJ time.shortcut`).
A signed shortcut may carry details of the iCloud account that signed it, and this repo is public.
