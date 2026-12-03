#!/bin/bash
# Generates SparkTrip.xcodeproj and opens it in Xcode.
# Usage:  ./setup.sh            (pick your Team in Xcode afterwards)
#         ./setup.sh ABCDE12345 (your Team ID, skips that step)
set -e
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing XcodeGen with Homebrew..."
    brew install xcodegen
  else
    echo "XcodeGen is needed. Install Homebrew from https://brew.sh then run: brew install xcodegen"
    exit 1
  fi
fi

TEAM="${1:-}"
sed "s/__TEAM_ID__/${TEAM}/" project.yml > .project.generated.yml
xcodegen generate --spec .project.generated.yml --project .
rm -f .project.generated.yml
open SparkTrip.xcodeproj
echo "Done. In Xcode: pick your iPhone at the top, then press Run (⌘R)."
