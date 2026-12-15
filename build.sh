#!/bin/bash
# Builds "build/Wallpaper Rail.app" from the Swift package. Needs Xcode installed.
set -euo pipefail
cd "$(dirname "$0")"
# SwiftUI's macros need full Xcode's toolchain, not just the command line tools.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# `./build.sh` for testers. `./build.sh appstore` for the App Store. `./build.sh website` for
# the website, kept up to date by Sparkle.
KIND="${1:-testers}"
FLAGS=()
[[ "$KIND" == "appstore" ]] && FLAGS=(-Xswiftc -DAPPSTORE)
[[ "$KIND" == "website" ]] && FLAGS=(--traits WEBSITE)
swift build -c release ${FLAGS[@]+"${FLAGS[@]}"}
APP="build/Wallpaper Rail.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Wallpapers "$APP/Contents/MacOS/Wallpaper Rail"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/container-migration.plist "$APP/Contents/Resources/"
ENTITLEMENTS=Resources/WallpaperRail.entitlements
# Signed for this Mac only until there's a certificate: SIGN_IDENTITY="Developer ID
# Application: …" signs it to be notarised, with the hardened runtime that needs.
IDENTITY="${SIGN_IDENTITY:--}"
SIGN=(codesign --force --sign "$IDENTITY")
[[ "$IDENTITY" != "-" ]] && SIGN+=(--options runtime --timestamp)

if [[ "$KIND" == "website" ]]; then
    # Sparkle, where the app finds it, told where to look for new versions and how to check
    # they came from us. Sandboxed, it installs them through its own helper.
    mkdir -p "$APP/Contents/Frameworks"
    cp -R .build/release/Sparkle.framework "$APP/Contents/Frameworks/"
    install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Wallpaper Rail"
    PLIST="$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string https://www.mullins1.com/wallpaper-rail/appcast.xml" "$PLIST"
    # Its private half is in the login keychain, where Sparkle's generate_appcast finds it.
    SPARKLE_KEY=$(cat Resources/sparkle-public-key.txt)
    /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $SPARKLE_KEY" "$PLIST"
    /usr/libexec/PlistBuddy -c "Add :SUEnableInstallerLauncherService bool true" "$PLIST"
    /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool true" "$PLIST"
    ENTITLEMENTS=.build/website.entitlements
    cp Resources/WallpaperRail.entitlements "$ENTITLEMENTS"
    ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$PLIST")
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.temporary-exception.mach-lookup.global-name array" \
        -c "Add :com.apple.security.temporary-exception.mach-lookup.global-name: string $ID-spks" \
        -c "Add :com.apple.security.temporary-exception.mach-lookup.global-name: string $ID-spki" "$ENTITLEMENTS"
    # Sparkle comes signed by its makers; signed again with ours when there is one.
    if [[ "$IDENTITY" != "-" ]]; then
        S="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
        "${SIGN[@]}" "$S/XPCServices/Installer.xpc"
        "${SIGN[@]}" --preserve-metadata=entitlements "$S/XPCServices/Downloader.xpc"
        "${SIGN[@]}" "$S/Autoupdate" "$S/Updater.app"
        "${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
    fi
fi
# Sandboxed, as the App Store needs.
"${SIGN[@]}" --entitlements "$ENTITLEMENTS" "$APP" >/dev/null
echo "Built $PWD/$APP"
