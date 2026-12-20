#!/bin/bash
# Builds the public download: a universal (Apple silicon + Intel) app,
# signed ad hoc (not notarized), in build/Monster-Dive-Mac.dmg.
set -euo pipefail
cd "$(dirname "$0")/.."
UNIVERSAL=1 NO_INSTALL=1 SIGN_IDENTITY=- ./scripts/build-app.sh
STAGE="build/dmg"
rm -rf "$STAGE" build/Monster-Dive-Mac.dmg
mkdir -p "$STAGE"
ditto "build/Monster Dive.app" "$STAGE/Monster Dive.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Monster Dive" -srcfolder "$STAGE" -ov -format UDZO build/Monster-Dive-Mac.dmg >/dev/null
rm -rf "$STAGE"
shasum -a 256 build/Monster-Dive-Mac.dmg
