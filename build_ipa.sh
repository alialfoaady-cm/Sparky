#!/bin/bash
# Builds Sparky.ipa for SideStore / AltStore. No iPhone or cable needed.
# Usage:  ./build_ipa.sh      -> creates Sparky.ipa in this folder
set -euo pipefail
cd "$(dirname "$0")"

if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Full Xcode is needed. Install it from the App Store, open it once, then run:"
  echo "  sudo xcode-select -s /Applications/Xcode.app"
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing XcodeGen with Homebrew..."
    brew install xcodegen
  else
    echo "XcodeGen is needed. Install Homebrew from https://brew.sh then run: brew install xcodegen"
    exit 1
  fi
fi

echo "Generating project..."
sed "s/__TEAM_ID__//" project.yml > .project.generated.yml
xcodegen generate --spec .project.generated.yml --project . --quiet
rm -f .project.generated.yml

echo "Building (takes a minute)..."
rm -rf build
xcodebuild -project SparkTrip.xcodeproj -target SparkTrip -configuration Release \
  -sdk iphoneos SYMROOT="$PWD/build" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build -quiet

APP="build/Release-iphoneos/SparkTrip.app"
EXT="$APP/PlugIns/SparkTripBroadcast.appex"
[ -d "$EXT" ] || { echo "Build problem: the screen-recording extension wasn't embedded."; exit 1; }

# Put the entitlements (App Group) in, so SideStore knows to set it up when it re-signs.
codesign -f -s - --entitlements Broadcast/SparkTripBroadcast.entitlements "$EXT"
codesign -f -s - --entitlements App/SparkTrip.entitlements "$APP"

rm -rf Payload Sparky.ipa SparkTrip.ipa
mkdir Payload
cp -R "$APP" Payload/
zip -qry Sparky.ipa Payload
rm -rf Payload

echo ""
echo "Done: $(pwd)/Sparky.ipa"
echo "AirDrop it to your iPhone, save to Files, then in SideStore: My Apps -> + -> pick Sparky.ipa"
open -R Sparky.ipa 2>/dev/null || true
