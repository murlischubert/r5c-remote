<div align="center">

<img src="docs/img/icon.png" width="112" alt="">

# R5C Remote

A free Mac app to monitor, record and remotely control the Canon EOS R5 C.<br>For Apple silicon, macOS 26 or later.

[![Download for Mac](https://img.shields.io/badge/Download-for_Mac-f5a02e?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.dmg)
[![Project page with live demo](https://img.shields.io/badge/Try_it-in_your_browser-2a2a2d?style=for-the-badge)](https://murlischubert.github.io/r5c-remote/#try)
[![Manual](https://img.shields.io/badge/Read-the_manual-2a2a2d?style=for-the-badge)](https://murlischubert.github.io/r5c-remote/help/)

[![Release](https://img.shields.io/github/v/release/murlischubert/r5c-remote)](https://github.com/murlischubert/r5c-remote/releases/latest)
[![MIT License](https://img.shields.io/github/license/murlischubert/r5c-remote)](LICENSE)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-blue)
![Apple silicon](https://img.shields.io/badge/Apple_silicon-arm64-blue)

</div>

![The app with the simulator's studio set](docs/img/photo.webp)

> **Early version.** Photo control over USB-C works with a real R5 C, tested on an M1 Pro and an M1 Max. Bursts, brackets, merging, capture cards and control in VIDEO mode have only been tested with the built-in simulator. You have an R5 C? [Tell us what works.](https://github.com/murlischubert/r5c-remote/issues/new?template=hardware-test.yml)

Unofficial project, not affiliated with or endorsed by Canon. Canon, EOS and Cinema EOS are trademarks of Canon Inc.

## Install

1. Download [R5C-Remote.dmg](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.dmg), open it and drag R5C Remote into the Applications folder. Or take [R5C-Remote.zip](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.zip) and move the app there yourself.
2. Open the app. macOS says that it cannot check it, because the app is not registered with Apple. Close the message.
3. Open System Settings › Privacy & Security, scroll down and click **Open Anyway**. You only need to do this once per version.

No camera at hand? Choose the simulator on the start screen. To check the download, compare `shasum -a 256 R5C-Remote.dmg` with `SHA256SUMS.txt` from the [release](https://github.com/murlischubert/r5c-remote/releases/latest).

## Features

| Series view | Focus bracket, merged |
|---|---|
| ![Seven exposures and the merged HDR picture](docs/img/series.webp) | ![A focus bracket merged to one sharp picture](docs/img/focus.webp) |
| **Grid with stars and series** | **Cinema Setup in VIDEO mode** |
| ![Contact sheet](docs/img/grid.webp) | ![Studio standards, slate and timecode](docs/img/studio.webp) |

| | Status |
|---|---|
| **Shoot** (switch on PHOTO) | |
| Settings, release, copying RAW and JPEG over USB-C | Tested with an R5 C |
| Continuous shooting with a button to hold | New, works in the simulator |
| Exposure brackets with 3 to 15 photos, in manual and automatic modes | New, works in the simulator |
| Focus brackets over a marked range | New, works in the simulator |
| Long exposures with BULB, interval series, start delay | New, works in the simulator |
| **Merge** | |
| HDR pictures (16-bit TIFF, JPEG) and 32-bit light (OpenEXR) | New, checked with calculated RAW files |
| Focus stacking with correction of lens breathing | New, checked against the simulator's scene |
| Time-lapse movies (HEVC, 10 bit) and star trails | New, works |
| **Choose** | |
| Filmstrip, grid and series view, stars as XMP for RAW files | New, works |
| Freeze, stills, wipe comparison | Works |
| **Measure and frame** | |
| RGB parade, waveform, vectorscope, histogram, audio meters | Works, checked against a reference calculation |
| Zebra, focus peaking, false color, LUTs, signal range correction | Works |
| Canon Log 3 for false color and scopes, built-in viewing LUT | Works, checked against Canon's published curve |
| Frame guides, safe areas, desqueeze, mirroring, zoom, clean output window | Works |
| **Film** | |
| Recording the incoming picture and sound on the Mac (HEVC, ProRes 422 LT) | Works in the simulator |
| Picture from an HDMI capture card or USB webcam mode | Built, not tried with hardware |
| Control in VIDEO mode over the WFT-R10: recording, shutter angle, ISO and base ISO, iris, white balance, focus, timecode | Built after the interface of related cameras, not tried with an R5 C |
| Studio standards, checklist, slate and camera report | Works in the simulator |

Photo and video are a physical switch on the camera. No app can change it, and recording formats can only be set on the camera.

## Build

Requires Xcode and pkgconf. The script downloads and builds the USB libraries and puts them into the app, so it runs on other Macs too.

```bash
brew install pkgconf
scripts/build-app.sh
open "dist/R5C Remote.app"
```

## First test with a real camera

**Never run gphoto2 or the app's USB control while the switch is on VIDEO.** One user reports that the R5 C froze until the battery was removed ([libgphoto2 #984](https://github.com/gphoto/libgphoto2/issues/984)).

### 1. Picture, switch on VIDEO

1. On the camera, set Linked to HDMI Monitor to On and OSD Output: HDMI to Off.
2. Connect the HDMI capture card and choose it on the start screen. macOS asks for camera access.
3. Film a black lens cap. The waveform should sit close to 0%. At about 6%, choose 16–235 in Exposure & Focus Aids.
4. Choose the card under Sound in the picture menu and record a short clip with the Mac button.
5. Pull the HDMI cable. The app should report that no new pictures arrive, or that the device is gone.

### 2. Control over the network, switch on VIDEO

1. Attach the WFT-R10. On the camera, set Power Saving Mode to Off and create a connection setting for Browser Remote with a user name and password. An Ethernet cable is the most reliable way.
2. Open the address of the camera in a browser first. The camera should ask for the login. Log out again.
3. In the app, choose “Network: Video (WFT-R10)” and connect.
4. Compare ISO, shutter, iris, white balance, timecode and cards with the camera's screen.
5. Change each setting once, in the app and on the camera. Both should follow.
6. Start and stop a recording in the app, then with the button on the camera. Both should appear under Slate.
7. Choose Camera › Save Connection Report, whether it worked or not.
8. If it did not work: Camera › Canon's Browser Remote Page. Use every control once, then save the report from that window.

### 3. Wired remote, switch on VIDEO

Connect an N3 remote such as the RS-80N3 and press it. Does recording start? User reports contradict each other.

### 4. Control over USB, switch on PHOTO

Connecting, settings, release and copying RAW files already work. These steps are still open, in this order, because the first ones are the harmless ones:

1. Enter the camera's PIN, turn off its Wi-Fi, connect it over USB, choose “USB: Photo” and confirm the switch position.
2. Choose RAW+JPEG and take a photo. Both files should appear as one entry in the filmstrip.
3. Take a photo with the button on the camera. It should appear within a few seconds.
4. Hold the burst button for two seconds, first with Low speed, then High speed, then High speed +. The camera has to stop when you let go. Compare the number of photos with the card.
5. Take an exposure bracket with three photos and Merge to HDR.
6. Try the focus arrows in Bracketing & Series, then mark a range and take five photos. Did the focus stay where the app put it?
7. Set the camera to BULB and expose for five seconds, then for 40 seconds. Stop one exposure early.
8. Choose “Camera live view” in the picture menu. Does a picture appear? Does it come back after a burst?
9. Pull the cable. The app should notice within a few seconds and reconnect without a battery pull.
10. Choose Camera › Save Connection Report, whether it worked or not. It contains the commands, replies and settings, but no names or serial numbers.

If the camera keeps shooting or does not react any more, switch it off. Every photo is on the card.

If the connection fails, these commands show why. `--list-all-config` opens a remote control session on the camera, exactly like the app does.

```bash
brew install gphoto2
gphoto2 --auto-detect
gphoto2 --summary          # contains the serial number, remove it before you share the text
gphoto2 --list-all-config > r5c-config.txt
```

## Development

The tests use the Homebrew copy of libgphoto2.

```bash
brew install libgphoto2 pkgconf
swift test
swift test --sanitize=thread --scratch-path .build/tsan
```

| Folder | Content |
|---|---|
| `Sources/CameraCore` | `CameraBackend` interface, simulator, brackets and series, connection report |
| `Sources/Merging` | HDR, focus stacking, star trails and time-lapse movies, in Metal |
| `Sources/Monitoring` | Picture sources, Metal pipeline, scopes, LUTs, movie recorder |
| `Sources/BrowserRemote` | Control in VIDEO mode over the camera's web server |
| `Sources/USBLink` | USB camera backend and the connection to the helper process |
| `Sources/GPhotoBridge`, `Sources/r5c-usb-helper` | libgphoto2 in a separate process, so a frozen camera cannot freeze the app |
| `Sources/R5CRemote` | The SwiftUI app |
| `docs` | Project page, help and known R5 C issues. The app contains a copy. |

The tests compare the GPU pipeline pixel by pixel with a simple CPU version in `Tests/MonitoringTests/ReferenceAnalyzer.swift`. `docs/demo.js` repeats the simulator's studio set for the browser.

Measure performance, with nothing else running:

```bash
R5C_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter benchmark
```

Create the screenshots:

```bash
brew install webp
scripts/make-screenshots.sh
```

GitHub Pages publishes the `docs` folder of the `main` branch.

For a release, change the version in `scripts/build-app.sh`, `docs/index.html` and `CHANGELOG.md`. Then run `scripts/package.sh`, which checks the app and puts all files for the release into `dist/release`.

## Credits

Canon does not document Browser Remote. What the app knows about it comes from reading the work of [Julian Schroden](https://julianschroden.com/series/Exploring-the-Canon-Browser-Remote-API/1/) (C100 Mark II), [Bitfocus Companion](https://github.com/bitfocus/companion-module-canon-xf) (XF405, XF705) and [Canon Browser Remote Dashboard](https://github.com/bakedpanda/canon-browser-remote-dashboard). No code was taken over. Merging uses published methods: image alignment after Baker and Matthews, Laplacian pyramids after Burt and Adelson, and the guided filter of He, Sun and Tang. The Canon Log 3 values were compared with the [colour-science](https://www.colour-science.org) library.

## License

[MIT](LICENSE). The app contains libgphoto2, libusb and libltdl, which are covered by the LGPL. See [third-party software](licenses/THIRD-PARTY.md); the source archives are part of every release.
