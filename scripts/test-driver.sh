#!/bin/zsh
# Runs the camera driver that ships with the app against a USB port that answers like a Canon EOS, without any hardware.
# It proves what the app does when the camera is busy, finds no focus or announces nothing: one click is one photo, and none is lost.
# Needs scripts/build-libs.sh once, for the source of the driver, and libgphoto2 from Homebrew like all tests. Takes about five minutes.
set -euo pipefail
root=${0:A:h:h}
sources=("$root"/.build/libs/build/libgphoto2-*(N/))
(( $#sources )) || { echo "Run scripts/build-libs.sh first" >&2; exit 1 }
source=$sources[1] bench="$root/.build/driver-bench"
rm -rf "$bench" && mkdir -p "$bench/camlibs" "$bench/iolibs" "$bench/home"
flags=(-O1 -g -w -bundle -undefined dynamic_lookup -DHAVE_CONFIG_H -D_GPHOTO2_INTERNAL_CODE "-I$source" "-I$source/libgphoto2_port" "-I$source/camlibs/ptp2")
files=(chdk config eos-lv-histogram fujiptpip library olympus-wrap ptp ptpip usb)
clang $flags -o "$bench/camlibs/ptp2.so" "$source/camlibs/ptp2/"${^files}.c
clang -O1 -g -w -bundle -undefined dynamic_lookup "-I$source" "-I$source/libgphoto2_port" -o "$bench/iolibs/usb1.so" "$root/Tests/DriverBench/fakeusb.c"
R5C_DRIVER="$bench" swift test --package-path "$root" --no-parallel --filter DriverTests
