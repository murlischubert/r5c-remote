#!/bin/zsh
# Renders the screenshots for docs/img. Requires cwebp (brew install webp).
set -euo pipefail
root=${0:A:h:h}
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
R5C_SNAPSHOT="$folder" swift test --package-path "$root" -c release -Xswiftc -enable-testing --filter "snapshots|filmPictures"
for name in photo maclive cinema framing compare studio bracket series focus grid film-live film-original film-photo; do
  cwebp -quiet -q 86 -resize 2400 0 "$folder/$name.png" -o "$root/docs/img/$name.webp"
done
# Small views keep their own size.
for name in movie-sheet; do
  cwebp -quiet -q 90 "$folder/$name.png" -o "$root/docs/img/$name.webp"
done
