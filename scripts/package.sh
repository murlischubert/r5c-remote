#!/bin/zsh
# Builds the files of a release in dist/release: disk image, library sources, checksums.
# Stops if the app would depend on this Mac in any way.
set -euo pipefail
root=${0:A:h:h}
app="$root/dist/R5C Remote.app"
release="$root/dist/release"
"$root/scripts/build-app.sh"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
grep -q "Version $version" "$root/docs/index.html" || { echo "docs/index.html does not mention version $version" >&2; exit 1 }
grep -q "^## $version" "$root/CHANGELOG.md" || { echo "CHANGELOG.md has no entry for $version" >&2; exit 1 }

for file in "$app"/Contents/{MacOS/*,Frameworks/*,PlugIns/*/*}; do
  [[ $(lipo -archs "$file") == arm64 ]] || { echo "Wrong architecture: $file" >&2; exit 1 }
  [[ $(vtool -show-build "$file" | awk '$1 == "minos" { print $2 }') == 26.0 ]] || { echo "Wrong minimum macOS: $file" >&2; exit 1 }
  if otool -L "$file" | tail -n +2 | grep -vE '^\s+(/usr/lib/|/System/|@rpath/)'; then echo "Outside library in $file" >&2; exit 1; fi
done
if grep -rlaF -e "$HOME" -e "$USER" -e /opt/homebrew "$app"; then echo "These files contain paths of this Mac" >&2; exit 1; fi

rm -rf "$release"
mkdir -p "$release"
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/R5C Remote.app"
ln -s /Applications "$staging/Applications"
ditto "$app/Contents/Resources/Licenses" "$staging/Licenses"
cp "$root/scripts/Read Me.txt" "$staging/"
hdiutil create -quiet -volname "R5C Remote $version" -srcfolder "$staging" -fs HFS+ -format UDZO "$release/R5C-Remote.dmg"
hdiutil verify -quiet "$release/R5C-Remote.dmg"
cp "$root"/.build/libs/sources/* "$release/"
cd "$release"
shasum -a 256 * > SHA256SUMS.txt
cat SHA256SUMS.txt
