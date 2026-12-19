#!/bin/zsh
# Builds the USB libraries that ship inside the app, from unmodified sources.
# Homebrew's copies only run on the macOS version they were built for.
# Result: .build/libs/root (libraries, headers), .build/libs/sources (the archives for the release).
set -euo pipefail
root=${0:A:h:h}
work="$root/.build/libs"
stage="$work/root"
# The libraries remember this path as a fallback for drivers. It does not exist and only root could create it.
prefix=/opt/r5c-remote
archives=(
  "5df9e774eb4ab6087a193afff84dcafe9f666e3443fe29e73e6779f659ff7f28 https://downloads.sourceforge.net/project/gphoto/libgphoto/2.5.34/libgphoto2-2.5.34.tar.bz2"
  "fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2"
  "2ef1067c16c97db930fd740cc9bc3d3ba9a583804ae5ac42cc3e8719e49e191e https://ftpmirror.gnu.org/libtool/libtool-2.6.2.tar.xz"
)
stamp=$(shasum -a 256 "$0" | cut -d' ' -f1)
if [[ -f "$work/stamp" && $(<"$work/stamp") == "$stamp" ]]; then echo "Libraries are up to date."; exit 0; fi

pkgconf=$(command -v pkgconf) || { echo "pkgconf is missing: brew install pkgconf" >&2; exit 1 }
rm -rf "$stage" "$work/build" "$work/stamp"
mkdir -p "$stage" "$work/build" "$work/sources"
for entry in $archives; do
  sum=${entry%% *} url=${entry#* } file="$work/sources/${entry:t}"
  [[ -f "$file" ]] || curl --fail --silent --show-error --location --output "$file" "$url"
  echo "$sum  $file" | shasum -a 256 --check --quiet
  tar -xf "$file" -C "$work/build"
done

# Only Apple's tools and the libraries built here, nothing from Homebrew.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin MACOSX_DEPLOYMENT_TARGET=26.0
export PKG_CONFIG="$pkgconf" PKG_CONFIG_LIBDIR="$stage$prefix/lib/pkgconfig"
export CC=/usr/bin/clang CFLAGS="-O2 -arch arm64 -ffile-prefix-map=$work/build=. -Werror=unguarded-availability-new" LDFLAGS="-arch arm64 -Wl,-headerpad_max_install_names"
jobs=$(sysctl -n hw.ncpu)

build() { # folder, configure options
  cd "$work/build/$1"; shift
  ./configure --quiet --prefix=$prefix --disable-static --disable-dependency-tracking "$@"
  make -s -j$jobs
  make -s install DESTDIR="$stage"
  # Let the next library find this one in the staging folder.
  rm -f "$stage$prefix"/lib/*.la
  for pc in "$stage$prefix"/lib/pkgconfig/*.pc(N); do sed -i '' "s|^prefix=$prefix|prefix=$stage$prefix|" "$pc"; done
}

# The SDK has pipe2, but macOS before 27 does not.
build libusb-1.0.30 ac_cv_func_pipe2=no
build libtool-2.6.2/libltdl --enable-ltdl-install
# Canon cameras need the ptp2 driver over USB only. No translations, no optional libraries.
build libgphoto2-2.5.34 --disable-nls --with-camlibs=ptp2 \
  --with-libexif=no --with-libxml-2.0=no --with-libcurl=no --with-gdlib=no --with-libtiff-4=no --with-libusb=no \
  LTDLINCL="-I$stage$prefix/include" LIBLTDL="-L$stage$prefix/lib -lltdl"

echo "$stamp" > "$work/stamp"
echo "Built: $stage$prefix"
