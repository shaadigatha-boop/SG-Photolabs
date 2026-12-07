#!/bin/bash
# Builds an UNSIGNED ShaadiGathaPhotoLab.ipa on a Mac with Xcode installed.
# Sideloadly / AltStore re-sign it with your Apple ID when installing.
#
#   chmod +x scripts/build-ipa.sh
#   ./scripts/build-ipa.sh
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD_DIR="$(pwd)/build"
rm -rf "$BUILD_DIR" ShaadiGathaPhotoLab.ipa

xcodebuild \
  -project ShaadiGathaPhotoLab.xcodeproj \
  -scheme ShaadiGathaPhotoLab \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$BUILD_DIR/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/ShaadiGathaPhotoLab.app"
mkdir -p "$BUILD_DIR/ipa/Payload"
cp -R "$APP" "$BUILD_DIR/ipa/Payload/"
(cd "$BUILD_DIR/ipa" && zip -qry ../../ShaadiGathaPhotoLab.ipa Payload)

echo ""
echo "Done: $(pwd)/ShaadiGathaPhotoLab.ipa"
