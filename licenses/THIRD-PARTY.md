# Third-party software

R5C Remote itself is under the [MIT License](../LICENSE). The app bundle also contains these libraries. Their source code is unmodified. They are linked dynamically and covered by the GNU Lesser General Public License, version 2.1 or later ([full text](LGPL-2.1.txt)).

| Library | Used for | Files in the app | Copyright |
|---|---|---|---|
| [libgphoto2](http://www.gphoto.org/), development version after 2.5.34, [commit 72df793](https://github.com/gphoto/libgphoto2/tree/72df7934301f3b169175c8857d264f2b330f99ba) of 2026-12-30, with its port library | Camera control over USB | `Frameworks/libgphoto2.6.dylib`, `Frameworks/libgphoto2_port.12.dylib`, `PlugIns/camlibs/ptp2.so`, `PlugIns/iolibs/usb1.so` | Marcus Meissner, Mariusz Woloszyn, Lutz Mueller, Scott Fritzinger, Axel Waggershauser, Hubert Figuiere and others |
| [libusb 1.0.30](https://libusb.info) | USB access | `Frameworks/libusb-1.0.0.dylib` | Johannes Erdfelt, Daniel Drake, Peter Stuge, Nathan Hjelm and others |
| [libltdl from GNU Libtool 2.6.2](https://www.gnu.org/software/libtool/) | Loading the camera driver | `Frameworks/libltdl.7.dylib` | Free Software Foundation, Inc. |

The complete lists of authors are in the source archives.

## Source code

Every [release](https://github.com/murlischubert/r5c-remote/releases) offers the exact source archives next to the app, in `Third-Party-Sources.zip`. `scripts/build-libs.sh` contains the checksums and all build options.

## Using your own version of a library

Replace the file inside `R5C Remote.app/Contents`, then sign the app again:

```bash
codesign --force --deep --sign - "R5C Remote.app"
```

Or change `scripts/build-libs.sh` and run `scripts/build-app.sh`.
