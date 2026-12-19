#!/bin/zsh
# Builds the files of a release in dist/release: disk image, ZIP file, library sources, checksums.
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
work=$(mktemp -d)
volume="/Volumes/R5C Remote $version"
[[ ! -e "$volume" ]] || { echo "Eject “${volume:t}” first" >&2; exit 1 }
trap 'hdiutil detach -quiet -force "$volume" 2>/dev/null; rm -rf "$work"' EXIT

# Both packages contain the same files.
files="$work/files"
mkdir "$files"
ditto "$app" "$files/R5C Remote.app"
ditto "$app/Contents/Resources/Licenses" "$files/Licenses"
cp "$root/scripts/Read Me.txt" "$files/"
ditto -c -k --norsrc --noextattr "$files" "$release/R5C-Remote.zip"

ln -s /Applications "$files/Applications"
mkdir "$files/.background"
swift "$root/scripts/make-dmg-background.swift" "$files/.background/background.tiff"
cp "$app/Contents/Resources/AppIcon.icns" "$files/.VolumeIcon.icns"
hdiutil create -quiet -volname "${volume:t}" -srcfolder "$files" -fs HFS+ -format UDRW "$work/layout.dmg"
hdiutil attach -quiet -nobrowse "$work/layout.dmg"
SetFile -a C "$volume"
swift "$root/scripts/make-dmg-layout.swift" "$volume"
cp "$volume/.DS_Store" "$work/DS_Store"
rm -rf "$volume/.fseventsd" "$volume/.Trashes"
sync
hdiutil detach -quiet "$volume"
hdiutil convert -quiet "$work/layout.dmg" -format UDZO -imagekey zlib-level=9 -o "$release/R5C-Remote.dmg"
hdiutil verify -quiet "$release/R5C-Remote.dmg"
# The layout refers to the background picture. That must not tell anything about this Mac. Without zero bytes, UTF-16 text is found too.
export LC_ALL=C
if tr -d '\0' < "$work/DS_Store" | grep -aF -e "$USER" -e "${work:t}" -e layout.dmg; then echo "The window layout contains data of this Mac" >&2; exit 1; fi

# The archives are compressed already. One file keeps the list of downloads short.
(cd "$root/.build/libs/sources" && zip -q -0 -X "$release/Third-Party-Sources.zip" *.tar.*)
(cd "$root/licenses" && zip -q -X "$release/Third-Party-Sources.zip" *)
cd "$release"
shasum -a 256 * > SHA256SUMS.txt
cat SHA256SUMS.txt
