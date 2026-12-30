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
# The development version of libgphoto2 after 2.5.34, always this one commit of 2026-12-30. It has the focus frames, Touch AF,
# subject detection, shutter mode and focus bracketing of EOS cameras, and the photos of the EOS R5 Mark II. No release has them yet.
gphoto=72df7934301f3b169175c8857d264f2b330f99ba
archives=(
  "ae8e077e808ff321d647148d4d879f2b54692b7b5dc639b36f8bf1cd096d0474 https://github.com/gphoto/libgphoto2/archive/$gphoto.tar.gz libgphoto2-$gphoto.tar.gz"
  "fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2"
  "2ef1067c16c97db930fd740cc9bc3d3ba9a583804ae5ac42cc3e8719e49e191e https://ftpmirror.gnu.org/libtool/libtool-2.6.2.tar.xz"
)
stamp=$(shasum -a 256 "$0" | cut -d' ' -f1)
if [[ -f "$work/stamp" && $(<"$work/stamp") == "$stamp" ]]; then echo "Libraries are up to date."; exit 0; fi

pkgconf=$(command -v pkgconf) || { echo "pkgconf is missing: brew install pkgconf" >&2; exit 1 }
# A source without a release has no configure script yet. GNU's tools write it and take no part in the build itself.
for tool in autoreconf:autoconf automake:automake autopoint:gettext glibtoolize:libtool; do
  command -v ${tool%%:*} >/dev/null || { echo "${tool%%:*} is missing: brew install ${tool#*:}" >&2; exit 1 }
done
rm -rf "$stage" "$work/build" "$work/stamp"
mkdir -p "$stage" "$work/build" "$work/sources"
for entry in $archives; do
  parts=(${=entry}) sum=$parts[1] url=$parts[2] file="$work/sources/${parts[3]:-${url:t}}"
  [[ -f "$file" ]] || curl --fail --silent --show-error --location --output "$file" "$url"
  echo "$sum  $file" | shasum -a 256 --check --quiet
  tar -xf "$file" -C "$work/build"
done

(cd "$work/build/libgphoto2-$gphoto" && LIBTOOLIZE=glibtoolize autoreconf --install --symlink >"$work/build/autoreconf.log" 2>&1) || { tail -20 "$work/build/autoreconf.log" >&2; exit 1 }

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
build libgphoto2-$gphoto --disable-nls --with-camlibs=ptp2 \
  --with-libexif=no --with-libxml-2.0=no --with-libcurl=no --with-gdlib=no --with-libtiff-4=no --with-libusb=no \
  LTDLINCL="-I$stage$prefix/include" LIBLTDL="-L$stage$prefix/lib -lltdl"

echo "$stamp" > "$work/stamp"
echo "Built: $stage$prefix"
