#!/bin/zsh
# Renders the screenshots for docs/img with the simulator. Requires cwebp (brew install webp).
set -euo pipefail
root=${0:A:h:h}
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
R5C_SNAPSHOT="$folder" swift test --package-path "$root" -c release -Xswiftc -enable-testing --filter "snapshots|filmPictures|workflowPictures"
for name in photo maclive home film-live film-photo; do
  cwebp -quiet -q 86 -resize 2400 0 "$folder/$name.png" -o "$root/docs/img/$name.webp"
done
# One picture for each workflow, from the step that shows best what it does.
typeset -A shots=(
  studio w-studio-frame focus w-studio-focus action w-action macro w-macro hdr w-hdr night w-night timelapse w-timelapse-plan stopmotion w-stopmotion film w-film livemovie w-livemovie
  scene w-scene-record interview w-interview slowmotion w-slowmotion event w-event monitor w-monitor-pq review w-review everything w-everything
)
for name in ${(k)shots}; do
  cwebp -quiet -q 84 -resize 2400 0 "$folder/$shots[$name].png" -o "$root/docs/img/wf-$name.webp"
done
# The same place of the live view as a negative and as a positive, for the slider on the project page.
for pair in film-original:film-negative film-live:film-positive; do
  sips -c 820 1552 --cropOffset 209 708 "$folder/${pair%%:*}.png" --out "$folder/${pair#*:}.png" >/dev/null
  cwebp -quiet -q 86 "$folder/${pair#*:}.png" -o "$root/docs/img/${pair#*:}.webp"
done
# The scopes, 320 points high above the status bar and to the right of the guide.
sips -c 640 2188 --cropOffset 1110 692 "$folder/w-monitor-scopes.png" --out "$folder/scopes.png" >/dev/null
# Small views keep their own size.
for name in movie-sheet scopes; do
  cwebp -quiet -q 90 "$folder/$name.png" -o "$root/docs/img/$name.webp"
done
