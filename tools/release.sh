#!/bin/bash
# Makes a website release of Wallpaper Rail from what is committed: the app zipped, what's new
# in it, and its update feeds signed with the key in the login keychain.
#
#   tools/release.sh beta       # offered only to copies with beta versions turned on
#   tools/release.sh release    # offered to everyone, betas included
#
# The version is Info.plist's. What's new is release-notes/<version>.txt, one change a line,
# kept short: it is the list shown in the app's update window. The feeds are added to from
# the website's copies (MULLINS1, default ~/projects/mullins1), so earlier versions stay in
# them. Ends by printing the website's add-release command.
set -euo pipefail
cd "$(dirname "$0")/.."
CHANNEL="${1:-}"
[[ "$CHANNEL" == "beta" || "$CHANNEL" == "release" ]] || { echo "Usage: tools/release.sh beta|release"; exit 1; }
SITE="${MULLINS1:-$HOME/projects/mullins1}"
PUBLIC="$SITE/public/wallpaper-rail"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
NOTES="release-notes/$VERSION.txt"
[[ -f "$NOTES" ]] || { echo "No $NOTES: write what's new, one change a line"; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit first: a release is built from what is committed"; exit 1; }
[[ -d "$SITE/public" ]] || { echo "No website at $SITE: set MULLINS1"; exit 1; }

./build.sh website
NAME="Wallpaper-Rail-$VERSION"
OUT="build/release/$VERSION"
rm -rf "$OUT"; mkdir -p "$OUT"
ditto -c -k --keepParent "build/Wallpaper Rail.app" "$OUT/$NAME.zip"

# What's new as a plain list, which the update window shows as it is.
{
    echo "<ul>"
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" ]] && continue
        line=${line//&/&amp;}; line=${line//</&lt;}; line=${line//>/&gt;}
        echo "  <li>$line</li>"
    done < "$NOTES"
    echo "</ul>"
} > "$OUT/$NAME.html"

GENERATE=.build/artifacts/sparkle/Sparkle/bin/generate_appcast
# One feed: its folder holds the website's copy of it as appcast.xml, and the new zip.
feed() {
    local dir="$OUT/$1" site="$PUBLIC/$2"
    mkdir -p "$dir"
    [[ -f "$site" ]] && cp "$site" "$dir/appcast.xml"
    cp "$OUT/$NAME.zip" "$OUT/$NAME.html" "$dir/"
    "$GENERATE" --download-url-prefix https://www.mullins1.com/wallpaper-rail/updates/ \
        --embed-release-notes --maximum-deltas 0 --maximum-versions 0 "$dir" >/dev/null
    cp "$dir/appcast.xml" "$OUT/$2"
}
feed beta appcast-beta.xml
[[ "$CHANNEL" == "release" ]] && feed release appcast.xml

ARGS=(--label "Download for Mac" --beta-appcast "$PWD/$OUT/appcast-beta.xml")
[[ "$CHANNEL" == "release" ]] && ARGS+=(--appcast "$PWD/$OUT/appcast.xml") || ARGS+=(--beta)
while IFS= read -r line || [[ -n "$line" ]]; do [[ -n "$line" ]] && ARGS+=(--note "$line"); done < "$NOTES"
echo "Made $OUT/$NAME.zip. To publish it, in $SITE:"
# Each word in single quotes, so what's new reads as written when pasted.
quote() { local s=${1//\'/\'\\\'\'}; printf " '%s'" "$s"; }
printf 'npm run add-release -- wallpaper-rail'
for word in "$VERSION" "$PWD/$OUT/$NAME.zip" "${ARGS[@]}"; do quote "$word"; done; echo
