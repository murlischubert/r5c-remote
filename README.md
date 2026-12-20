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

> **Early version.** Everything has been tested with the built-in simulator, nothing yet with a real camera or capture card. You have an R5 C? [Tell us what works.](https://github.com/murlischubert/r5c-remote/issues/new?template=hardware-test.yml)

Unofficial project, not affiliated with or endorsed by Canon. Canon, EOS and Cinema EOS are trademarks of Canon Inc.

## Install

1. Download [R5C-Remote.dmg](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.dmg), open it and drag R5C Remote into the Applications folder. Or take [R5C-Remote.zip](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.zip) and move the app there yourself.
2. Open the app. macOS says that it cannot check it, because the app is not registered with Apple. Close the message.
3. Open System Settings › Privacy & Security, scroll down and click **Open Anyway**. You only need to do this once per version.

No camera at hand? Choose the simulator on the start screen. To check the download, compare `shasum -a 256 R5C-Remote.dmg` with `SHA256SUMS.txt` from the [release](https://github.com/murlischubert/r5c-remote/releases/latest).

## Features

| | Status |
|---|---|
| RGB parade, waveform, vectorscope, histogram, audio meters | Works, checked against a reference calculation |
| Zebra, focus peaking, false color, LUTs, signal range correction | Works |
| Frame guides, safe areas, desqueeze, mirroring, zoom, clean output window | Works |
| Freeze, stills, wipe comparison | Works |
| Recording the incoming picture and sound on the Mac (HEVC, ProRes 422 LT) | Works in the simulator |
| Picture from an HDMI capture card or USB webcam mode | Built, not tried with hardware |
| Settings, release, copying RAW and JPEG over USB (switch on PHOTO) | Built, not tried with a camera |
| Focus stacking, exposure brackets, interval shooting | Works in the simulator |
| Control in VIDEO mode over the WFT-R10: recording, shutter angle, ISO and base ISO, iris, white balance, focus, timecode | Built after the interface of related cameras, not tried with an R5 C |
| Canon Log 3 for false color and scopes, built-in viewing LUT | Works, checked against Canon's published curve |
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

1. Enter the camera's PIN, turn off its Wi-Fi, and connect it over USB.
2. Choose “USB: Photo” and confirm the switch position.
3. Are the settings complete? Do the dials on the camera still work?
4. Change ISO, take a photo in RAW+JPEG, and check that both files arrive.
5. Choose “Camera live view” in the picture menu. Does a picture appear?
6. Try the focus buttons, then a stack with three frames.
7. Pull the cable. The app should notice within a few seconds and reconnect without a battery pull.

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
| `Sources/CameraCore` | `CameraBackend` interface, simulator, capture sequences |
| `Sources/Monitoring` | Picture sources, Metal pipeline, scopes, LUTs, movie recorder |
| `Sources/BrowserRemote` | Control in VIDEO mode over the camera's web server, and the connection report |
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

Canon does not document Browser Remote. What the app knows about it comes from reading the work of [Julian Schroden](https://julianschroden.com/series/Exploring-the-Canon-Browser-Remote-API/1/) (C100 Mark II), [Bitfocus Companion](https://github.com/bitfocus/companion-module-canon-xf) (XF405, XF705) and [Canon Browser Remote Dashboard](https://github.com/bakedpanda/canon-browser-remote-dashboard). No code was taken over. The Canon Log 3 values were compared with the [colour-science](https://www.colour-science.org) library.

## License

[MIT](LICENSE). The app contains libgphoto2, libusb and libltdl, which are covered by the LGPL. See [third-party software](licenses/THIRD-PARTY.md); the source archives are part of every release.
