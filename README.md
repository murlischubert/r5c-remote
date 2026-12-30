<div align="center">

<img src="docs/img/icon.png" width="112" alt="">

# R5C Remote

What are you shooting? A free, open-source Mac app for the Canon EOS R5 C that guides you through 15 kinds of jobs, on both sides of its switch.<br>For Apple silicon, macOS 26 or later.

[![Download for Mac](https://img.shields.io/badge/Download-for_Mac-f5a02e?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.dmg)
[![Project page with live demo](https://img.shields.io/badge/Try_it-in_your_browser-2a2a2d?style=for-the-badge)](https://murlischubert.github.io/r5c-remote/#try)
[![Manual](https://img.shields.io/badge/Read-the_manual-2a2a2d?style=for-the-badge)](https://murlischubert.github.io/r5c-remote/help/)

[![Release](https://img.shields.io/github/v/release/murlischubert/r5c-remote)](https://github.com/murlischubert/r5c-remote/releases/latest)
[![MIT License](https://img.shields.io/github/license/murlischubert/r5c-remote)](LICENSE)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-blue)
![Apple silicon](https://img.shields.io/badge/Apple_silicon-arm64-blue)

</div>

![The first page with the workflows for PHOTO and VIDEO (Cinema)](docs/img/home.webp)

Tell the app the job, and it shows the steps in order, the camera settings that work, each with its reason, and one button for the picture. Everything else stays out of the way, and one search (⌘K) away.

| PHOTO, over USB-C | VIDEO (Cinema), over the WFT-R10 | Both, or without a camera |
|---|---|---|
| Studio & Portrait · Action · Macro & Product · Rooms & Landscapes · Night & Long Exposure · Time-Lapse · Stop Motion · Scan Film · Record the Live View | Scenes & Takes · Interview · Slow & Fast Motion · Events & Streams | Monitor · Review & Deliver · All Tools |

> **Early version.** Version 0.9.0 has a new camera driver, which has not been tried with a real R5 C yet, and neither have its new functions: focusing by a click, focus frames, subject detection, shutter mode and focus bracketing by the camera. The workflows with their guides, stop motion, following the light at sunset, presets, delivering photos and the scales for HDR have been tested with the built-in simulator. Scanning film has not been tried with real film yet. The other functions in PHOTO over USB-C worked with a real R5 C and the driver before: settings, live view, bursts, brackets, merging, movies from series and the photo browser, tested on an M1 Pro and an M1 Max. The HDMI picture, capture cards and control in VIDEO (Cinema) have only been tested with the built-in simulator.

**No Canon software needed.** The camera driver is inside the app. It is best to quit EOS Utility and EOS Webcam Utility before you connect: the camera talks to one program at a time, and Canon's tools can block it. You have an R5 C? [Tell us what works.](https://github.com/murlischubert/r5c-remote/issues/new?template=hardware-test.yml)

Unofficial project, not affiliated with or endorsed by Canon. Canon, EOS and Cinema EOS are trademarks of Canon Inc.

## Why open source

- **Free, without a catch.** No trial, no activation, no account, as many Macs as you like. MIT licensed.
- **Made for one camera, both sides.** Stills over USB-C and Cinema EOS over the WFT-R10, instead of the smallest common denominator of a thousand cameras.
- **You can look inside.** The code that presses the release, the driver with its exact version, more than 500 tests, and every bug we found.
- **Marked, not claimed.** Every function below says whether it was tried with a real R5 C.
- **Bring your camera.** New in 1.0, as an experiment: settings, release, photos and live view for Nikon, Sony and Fujifilm. Nobody here has one, so it was only tested with imitated cameras. If you have one, [tell us what works](https://github.com/murlischubert/r5c-remote/issues/new?template=new-camera.yml). The R5 C stays the measure of everything: nothing in the app gets smaller for another camera.

## Install

1. Download [R5C-Remote.dmg](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.dmg), open it and drag R5C Remote into the Applications folder. Or take [R5C-Remote.zip](https://github.com/murlischubert/r5c-remote/releases/latest/download/R5C-Remote.zip) and move the app there yourself.
2. Open the app. macOS says that it cannot check it, because the app is not registered with Apple. Close the message.
3. Open System Settings › Privacy & Security, scroll down and click **Open Anyway**. You only need to do this once per version.

If macOS says that the app is damaged, or there is no **Open Anyway**, open Terminal and type:

```
xattr -dr com.apple.quarantine "/Applications/R5C Remote.app"
```

This removes the mark that macOS puts on every download, so macOS no longer checks R5C Remote when it opens. Only do this with the app from the release page, best after comparing the checksum below. The quotes are needed because of the space in the name.

No camera at hand? Choose a workflow for PHOTO or VIDEO (Cinema), and then **Simulator**. To hear about new versions, choose R5C Remote › Check for Updates Automatically. To check the download, compare `shasum -a 256 R5C-Remote.dmg` with `SHA256SUMS.txt` from the [release](https://github.com/murlischubert/r5c-remote/releases/latest).

Connect over USB only while the switch of the camera is on **PHOTO**. In VIDEO (Cinema), USB control can freeze the R5 C until you remove the battery.

## Features

| Time-Lapse: from the event to the plan | Interview: skin on its line |
|---|---|
| ![The guide with a plan for a time-lapse](docs/img/wf-timelapse.webp) | ![Spot meter, skin zebra and vectorscope](docs/img/wf-interview.webp) |
| **Stop Motion: the last frame shines through** | **Monitor: PQ in nits** |
| ![The last frame as an overlay over the live view](docs/img/wf-stopmotion.webp) | ![Waveform of an HDR signal in nits](docs/img/wf-monitor.webp) |

| | Status |
|---|---|
| **Workflows** | |
| 15 jobs with a guide, tools and main button of their own | Tested in the simulator |
| Suggestions for program, ISO, aperture, shutter, white balance and format, compared with the camera, each with its reason, to set or to keep | Tested in the simulator |
| Planners for time-lapse, stars (NPF rule), dark filters, focus stacks and slow motion | Tested in the simulator |
| Camera presets, search for every function | Tested in the simulator |
| **Shoot** (switch on PHOTO) | |
| Settings, release, copying RAW and JPEG over USB-C | Tested with an R5 C |
| Locked settings in Av, Tv, P, BULB and A+ with the reason, refused values reported | Tested with an R5 C |
| Notice when the live view does not show the exposure | Tested with an R5 C |
| An (i) with an explanation next to every setting and function, with units | Tested with an R5 C |
| Continuous shooting with a button to hold | Tested with an R5 C |
| Exposure brackets with 3 to 15 photos, in manual and automatic modes | Tested with an R5 C |
| Focus brackets over a marked range | Tested with an R5 C |
| Long exposures with BULB | Tested with an R5 C |
| Interval series, start delay | Tested with an R5 C |
| Focusing by a click in the live view, focus frames of the camera | New, tested in the simulator |
| Subject and eye detection, shutter mode, set from the Mac | New, tested in the simulator |
| Focus brackets that the camera takes by itself after one release | New, tested in the simulator |
| Stop motion with overlay, preview and frames left out, also over several days | Tested in the simulator |
| Exposure that follows a sunset, and movies without jumps of brightness | Tested in the simulator |
| **Merge** | |
| HDR pictures (16-bit TIFF, JPEG) | Tested with an R5 C |
| 32-bit light (OpenEXR) | Tested with an R5 C |
| Focus stacking with correction of lens breathing | Tested with an R5 C |
| Star trails | Tested with an R5 C |
| **Scan film** (negatives and slides on a light table, see [Scan film](https://murlischubert.github.io/r5c-remote/film.html)) | |
| Live view of a negative as a positive, developing with the curves of 22 films, crop, tone, color, rolls and recipes | New, works in the simulator and with calculated RAW files, not tried with real film |
| Positives as JPEG or 16-bit TIFF, recipes as .cube LUT | New, checked against the viewer |
| Recipes as settings for Lightroom and Camera Raw (.xmp) | New, an approximation, not tried in Lightroom |
| **Browse and deliver** | |
| Filmstrip, grid and series view | Tested with an R5 C |
| Days and any other folder, with series and stars from earlier sessions | Tested with an R5 C |
| Deleting photos and series, to the Trash with undo, never on the card | Tested with an R5 C |
| Correcting the position of the first photo after turning the camera | Tested with an R5 C |
| Stars below every photo, as XMP for RAW files | Tested with an R5 C |
| Freeze, stills, wipe comparison | Tested with an R5 C |
| File names with client, date and running number | New, tested in the simulator |
| Second copy of every photo on another disk, read back and compared | New, tested in the simulator |
| Delivering the best photos: originals with their stars, or JPEG in the size you need | Tested in the simulator |
| **Measure and frame** | |
| RGB parade, waveform, vectorscope, histogram | Tested with an R5 C, checked against a reference calculation |
| Audio meters, signal range correction | Works in the simulator |
| Zebra, focus peaking, false color, LUTs | Tested with an R5 C |
| Canon Log 3 for false color and scopes, built-in viewing LUT | Works, checked against Canon's published curve |
| Spot meter, second zebra and skin line in the vectorscope, PQ and HLG in nits and stops | Tested in the simulator |
| Overlay of the last photo or a layout | Tested in the simulator |
| Frame guides, safe areas, desqueeze, mirroring, zoom, clean output window | Tested with an R5 C |
| **Movies and clips** | |
| Filming in PHOTO: the live view over USB recorded on the Mac, while you keep shooting | Tested with an R5 C |
| Movies from series: time-lapse, stop motion, focus pull, exposure ramp, as HEVC or ProRes from 1 to 60 fps | Tested with an R5 C |
| Movies play in the viewer | Tested with an R5 C |
| Which camera modes each series needs, with tips, in the tool | Tested with an R5 C |
| Recording on this Mac from a capture card (HEVC, ProRes 422 LT, with sound) | Works in the simulator |
| Picture from a webcam | Works |
| Picture from an HDMI capture card or the webcam mode of the R5 C | Built, not tried with hardware |
| Control in VIDEO (Cinema) over the WFT-R10: clips, shutter angle, ISO and base ISO, iris, white balance, focus, timecode | Built after the interface of related cameras, not tried with an R5 C |
| Suggested settings, checklist, slate and camera report | Works in the simulator |
| Slow & Fast Motion from 1 to 120 fps, interval, frame by frame, pre-recording, continuous recording: planned in the app, compared with the mode the camera reports | New, tested in the simulator |
| **Around it** | |
| Actions for Apple's Shortcuts app, and with it for Siri and Stream Deck | New, tested in the simulator |
| No Canon software needed | Tested with an R5 C |
| EOS Utility and EOS Webcam Utility named before connecting, because they can block the camera | New, not yet tried with Canon's programs |
| Check for updates on GitHub, by hand or once a day if you turn it on; one click loads the new version and compares its checksum, nothing is installed by itself | Check works, download new |

PHOTO and VIDEO (Cinema) are positions of a physical switch on the camera. No app can change it, and recording formats can only be set on the camera.

## Cameras

Made for the EOS R5 C, and it always comes first. The camera driver inside the app knows many more Canon EOS cameras, and Nikon, Sony and Fujifilm come along with the basics, as an experiment:

| Camera | What to expect over USB | Limits | State |
|---|---|---|---|
| **EOS R5 C** | Everything: settings, release, RAW copies, live view and its recording on the Mac, bursts, brackets, BULB. New: focus frames, focusing by a click, subject and eye detection, shutter mode, focus bracketing by the camera. Control in VIDEO (Cinema) over the WFT-R10 | The new driver and its functions, control in VIDEO (Cinema) and the HDMI picture are built, but not confirmed with the camera yet | PHOTO tested with the driver before 0.9.0 |
| **EOS R, RP, R3, R5, R6, R6 Mark II, R7, R8, R10, R50, R100** | Settings, release, RAW copies, live view, exposure brackets, interval series. If the camera offers them over USB: bursts, BULB, focus brackets, focus frames, focusing by a click, subject and eye detection, shutter mode, focus bracketing by the camera | Photos only, no recording of clips. The authors of the driver used single new functions with real cameras: focus frames with the EOS R and R50 ([source](https://github.com/gphoto/libgphoto2/commit/fb640957)), focusing by a click ([source](https://github.com/gphoto/libgphoto2/pull/1299)) and focus bracketing by the camera ([source](https://github.com/gphoto/libgphoto2/pull/1341)) with the R6 Mark II, subject detection and shutter mode with the R50 ([source](https://github.com/gphoto/libgphoto2/pull/1512)) | Expected, not tried |
| **EOS R5 Mark II** | As above. New: its photos should reach the Mac, so series and merging can work too | The driver now understands how this camera announces photos. Its author tried that with a real R5 Mark II ([source](https://github.com/gphoto/libgphoto2/pull/1446)), but nobody has with this app | Expected, not tried |
| **EOS R6 Mark III, R1** | As above | Photos of the R6 Mark III reach a computer with the new driver when they go to its memory ([report](https://github.com/gphoto/libgphoto2/issues/1200)). This app saves them on the card first, and whether these two cameras announce them there like the R5 Mark II is not confirmed. If not, the photo is on the card, and an error appears after 90 seconds | With limits, not tried |
| **EOS R50 V** | As with the EOS R | With the driver before, the release on the camera itself was often blocked while a computer was connected ([report](https://github.com/gphoto/libgphoto2/issues/1514)). The new driver no longer locks the dials, which may solve it | With limits, not tried |
| **EOS 5D Mark II, III, IV, 5DS, 5DS R, 6D, 6D Mark II, 7D, 7D Mark II, 1D Mark IV, 1D C, 1D X, 1D X Mark II, III** | Settings, release, RAW copies, live view, exposure brackets, interval series. Bursts, BULB and focus brackets if the camera offers them over USB | No focus frames and no focusing by a click. Live view and focus moves keep the mirror up. The older the camera, the more functions can be missing | Expected, not tried |
| **EOS 40D, 50D, 60D, 70D, 77D, 80D, 90D, 100D, 200D, 250D, 450D to 850D, 1000D to 4000D, and their Rebel and Kiss versions** | As with the EOS 5D | The same. Bursts and BULB can be missing on the first models with live view, such as 40D, 450D and 1000D | Expected, not tried |
| **EOS-1D Mark III** | Settings, release, RAW copies | No live view, so no focus brackets | With limits, not tried |
| **EOS M6 Mark II, M50 Mark II** | As with the EOS 5D | According to the driver project, closer to an EOS R than to the other M models. Photos only | Expected, not tried |
| **EOS M2, M3, M5, M6, M10, M50, M100, M200** | Settings, release, copies | Bursts, BULB and focus brackets can be missing. Users of the driver report errors after long series (M50: [report 735](https://github.com/gphoto/libgphoto2/issues/735), [report 440](https://github.com/gphoto/libgphoto2/issues/440)) and settings that do not stick (M10: [report 148](https://github.com/gphoto/libgphoto2/issues/148)) | With limits, not tried |
| **EOS M, the first one** | None | The driver cannot release it ([source](https://github.com/gphoto/libgphoto2/issues/446)) | Not usable |
| **EOS 300D, 350D, 400D, 10D, 20D, 30D, 5D (2005), 1D Mark II** | None | From the time before Canon's remote control over USB as the app needs it | Not usable |
| **Cinema EOS such as C50, C70, C80, C300, C400, and new models such as R6 V and R8 Mark II** | None over USB | The driver does not know them, so the app says that it found no Canon EOS camera. Browser Remote of Cinema EOS cameras has not been tried | Not usable |
| **Nikon Z5, Z6, Z7, Z8, Z9, Zf, Zfc, Z30, Z50 and their newer versions; D series such as D500, D750, D780, D850, D5, D6** | New, as an experiment: settings (ISO, aperture, shutter speed, exposure compensation, white balance), release, photos on the Mac, live view, interval series, and exposure brackets in M | No bursts, BULB, focus series, focus frames or focusing by a click. Photos go to the card and are copied from there. The exposure mode is set on the dial | Experimental, not tried |
| **Sony Alpha such as A7 III, IV, V, A7R III to V, A7S III, A9 III, A1, A6400, A6700, A7C II, FX3, ZV-E10** | New, as an experiment: settings (ISO, aperture, shutter speed, exposure compensation, white balance), release, photos on the Mac, live view, interval series, and exposure brackets in M | The same. USB connection on the camera: PC Remote, with photos saved to PC and camera. The camera hands every photo to the Mac first, and the app keeps it safe there until it is in your folder | Experimental, not tried |
| **Fujifilm X-T2 to X-T5, X-T30, X-T50, X-H1, X-H2, X-H2S, X-S10, X-S20, X-Pro2, X-Pro3, X-M5, X100V, X100VI, GFX** | New, as an experiment: settings (ISO, aperture, shutter speed, exposure compensation, white balance), release, photos on the Mac, live view, interval series, and exposure brackets in M | The same. Connection mode on the camera: USB tether shooting. Whether the camera also saves to its card is up to its own menu | Experimental, not tried |
| **Canon PowerShot and IXUS, cameras of other brands** | None | The app does not control them | Not usable |
| **Any camera with HDMI, any webcam** | Picture with scopes, false color, LUTs, frame guides, freeze, comparison and recording on the Mac | No control. HDMI needs a capture card, which has not been tried yet; webcams work | Webcams work |

- **Only the EOS R5 C has been tested with this app.** Everything else in the table comes from the source code of the camera driver [libgphoto2](https://github.com/gphoto/libgphoto2), in its development version of 2026-12-30 after 2.5.34, and from reports of its users.
- If several cameras are connected, the app always takes the R5 C. Nikon, Sony and Fujifilm have only been tested with imitated cameras. Begin with a photo you can afford to lose, and look at the card of the camera as well.
- Focus frames and focusing by a click need the size of the sensor, which the camera does not tell. The app knows it for the EOS R cameras in the table. They also need the whole sensor in the live view, so they are off with another aspect ratio.
- The app shows what your camera offers over USB. Functions it does not offer are switched off.
- USB control is for photos. Control in VIDEO (Cinema) over the network is made for the EOS R5 C with the WFT-R10.
- The bar for PHOTO and VIDEO (Cinema), the guide for the switch, Cinema Setup and the marks for Canon Log 3 describe the EOS R5 C. On other cameras, choose a photo mode before you connect.
- An EOS needs a card. Every photo is saved there first and then copied.
- Focus brackets need an autofocus lens with its switch on AF.
- Merging RAW files needs a macOS version that knows the RAW format of the camera. macOS 27 knows all Canon cameras in the table that can be controlled. For the newest ones, macOS 26 may need an update, or you can merge JPEG files.

## Build

Requires Xcode, pkgconf and GNU's build tools, because the camera driver comes straight from the source of its project. The script downloads and builds the USB libraries and puts them into the app, so it runs on other Macs too.

```bash
brew install pkgconf autoconf automake libtool gettext
scripts/build-app.sh
open "dist/R5C Remote.app"
```

## First test with a real camera

**Never run gphoto2 or the app's USB control while the switch is on VIDEO (Cinema).** One user reports that the R5 C froze until the battery was removed ([libgphoto2 #984](https://github.com/gphoto/libgphoto2/issues/984)).

### 1. Picture, switch on VIDEO (Cinema)

1. On the camera, set Linked to HDMI Monitor to On and OSD Output: HDMI to Off.
2. Connect the HDMI capture card and choose it under Picture in the step Connect. macOS asks for camera access.
3. Film a black lens cap. The waveform should sit close to 0%. At about 6%, choose 16–235 in Exposure & Focus Aids.
4. Choose the card under Sound in the picture menu and make a short recording with **Record on Mac**.
5. Pull the HDMI cable. The app should report that no new pictures arrive, or that the device is gone.

### 2. Control over the network, switch on VIDEO (Cinema)

1. Attach the WFT-R10. On the camera, set Power Saving Mode to Off and create a connection setting for Browser Remote with a user name and password. An Ethernet cable is the most reliable way.
2. Open the address of the camera in a browser first. The camera should ask for the login. Log out again.
3. In the app, choose “Network: VIDEO (Cinema)” and connect.
4. Compare ISO, shutter, iris, white balance, timecode and cards with the camera's screen.
5. Change each setting once, in the app and on the camera. Both should follow.
6. Start and stop a clip in the app, then with the button on the camera. Both should appear in the list of takes.
7. Choose Camera › Save Connection Report, whether it worked or not.
8. If it did not work: Camera › Canon's Browser Remote Page. Use every control once, then save the report from that window.

### 3. Wired remote, switch on VIDEO (Cinema)

Connect an N3 remote such as the RS-80N3 and press it. Does a clip start? User reports contradict each other.

### 4. Control over USB, switch on PHOTO

Connecting, settings, release, RAW files, bursts, brackets, merging and BULB already work. This is the order for a first test, because the first steps are the harmless ones. New in this version are steps 23 to 27. Because the camera driver is new too, please repeat steps 1 to 11 as well:

1. Enter the camera's PIN, turn off its Wi-Fi, connect it over USB, choose “USB: PHOTO” and confirm the switch position.
2. Choose RAW+JPEG and take a photo. Both files should appear as one entry in the filmstrip.
3. Take a photo with the button on the camera. It should appear within a few seconds.
4. Hold the burst button for two seconds, first with Low speed, then High speed, then High speed +. The camera has to stop when you let go. Compare the number of photos with the card.
5. Take an exposure bracket with three photos and Merge to HDR.
6. Try the focus arrows in Bracketing & Series, then mark a range and take five photos. Did the focus stay where the app put it?
7. Set the camera to BULB and expose for five seconds, then for 40 seconds. Stop one exposure early.
8. Turn the camera from horizontal to vertical and take a focus bracket right away. The first photo should turn upright when the second one arrives, and Merge Focus should work at the first attempt.
9. Quit the app and open it again. Today's photos should be there, with series and stars.
10. Delete a photo and a series, check the Trash, and bring them back with ⌘Z. The photos on the card must still be there.
11. Choose “Camera live view” in the picture menu. Does a picture appear? Does it come back after a burst? In M with a fixed ISO, change the shutter speed by three stops: does the live view get darker? If not, look at Expo. simulation in the shooting menu of the camera, and note whether the app shows its hint.
12. Take an exposure bracket with 15 photos at ⅓ EV in M, and a focus bracket with 10 photos. Both should end without an error message, also while live view is on. Then right-click one of the series, choose Make Movie…, and play the movie in the viewer.
13. Set the camera to Av in the app. The shutter speed should show a lock, and the (i) next to it should say why. If the camera ever does not take a value, the app should say so.
14. Pull the cable. The app should notice within a few seconds and reconnect without a battery pull.
15. Open EOS Utility, then choose “USB: PHOTO”. The question about the switch should name EOS Utility. Quit it and connect.
16. Choose R5C Remote › Check for Updates…. It should say that your version is the latest one, or name a newer one and load it with one click.
17. Use a card without photos you still need, because formatting deletes everything on it. Take a photo, and format the card in the camera while the app stays connected. More than ten minutes after the first photo, take another one. It should arrive on the Mac, also if the camera starts its numbers again.
18. Put a negative on a light table and choose the workflow Scan Film. The live view should turn into a positive. Take a RAW photo, click Pick Film Base on a clear place, and compare the colors with a print or your memory of the scene. Save a positive, and note the film, the light and what looks wrong.
19. Choose the workflow Studio & Portrait. Do the suggestions fit your camera? Click Apply All, and check on the camera that every value has arrived. Save a preset, change something, and bring it back.
20. Choose Time-Lapse with Light on Changing, and take 60 photos while you slowly dim a lamp. The shutter speed should follow in small steps, and the movie should not flicker.
21. With the lens on AF, take three frames in Stop Motion. Only the first one should focus.
22. Do the dials and buttons of the camera react while it is connected? Does its screen come back when you disconnect?
23. Start the camera live view, switch on Focus below the picture (⌥⌘K), and click something in a corner. Does the camera focus there, and does the green frame sit on it? Try it with the camera turned to vertical, too.
24. Look at the frames while a person walks through the picture, with AI Servo and with One Shot. Are they where the camera draws them on its own screen? Change Subject to detect and Eye detection, and compare with the menus of the camera.
25. Change the shutter mode in the Camera tool to each of its three values, and compare with the menu of the camera. Does “Mechanical” mean mechanical?
26. In Macro & Product, choose Focus moved by: Camera, 10 photos, increment 4. Focus on the nearest part with a click and start. All ten photos should arrive as one series, and focus bracketing should be off in the camera afterwards.
27. In Stop Motion, click to focus and take three frames. None of them should focus again, and with the lens on AF the photos should not fail.
28. With the switch on VIDEO (Cinema) and the WFT-R10, choose Slow & Fast Motion. Set Recording Mode on the camera to each special mode, one after the other. Does the app name the right one, and warn about a wrong one? In Frame Recording, press the red button in the app five times: each press should take its frames, and the list should show one take with five presses.
29. Choose Camera › Save Connection Report, whether it worked or not. It contains the commands, replies and settings, but no names or serial numbers.

If the camera keeps shooting or does not react any more, switch it off. Every photo is on the card.

If the connection fails, these commands show why. `--list-all-config` opens a remote control session on the camera, exactly like the app does.

```bash
brew install gphoto2
gphoto2 --auto-detect
gphoto2 --summary          # contains the serial number, remove it before you share the text
gphoto2 --list-all-config > r5c-config.txt
```

## Development

The tests use the Homebrew copy of libgphoto2, and the app its own, newer one. Both have the same interface.

```bash
brew install libgphoto2 pkgconf
swift test
swift test --no-parallel --sanitize=thread --scratch-path .build/tsan
scripts/test-driver.sh
```

The last one runs the camera driver of the app against a USB port that answers like an EOS: busy at the wrong moment, without focus, with late files, or silent. One click has to be one photo, and none may get lost.

| Folder | Content |
|---|---|
| `Sources/CameraCore` | `CameraBackend` interface, simulator, brackets and series, connection report |
| `Sources/Merging` | HDR, focus stacking, star trails and time-lapse movies, in Metal |
| `Sources/FilmScan` | Films, recipes, measuring and developing negatives and slides |
| `Sources/Monitoring` | Picture sources, Metal pipeline, scopes, LUTs, movie recorder |
| `Sources/BrowserRemote` | Control in VIDEO (Cinema) over the camera's web server |
| `Sources/USBLink` | USB camera backend and the connection to the helper process |
| `Sources/GPhotoBridge`, `Sources/r5c-usb-helper` | libgphoto2 in a separate process, so a frozen camera cannot freeze the app |
| `Sources/R5CRemote` | The SwiftUI app |
| `Tests/DriverBench` | The USB port that answers like an EOS |
| `docs` | Project page, help and known R5 C issues. The app contains a copy. |

The tests compare the GPU pipeline pixel by pixel with a simple CPU version in `Tests/MonitoringTests/ReferenceAnalyzer.swift`. `docs/demo.js` repeats the simulator's studio set for the browser.

Measure performance, with nothing else running:

```bash
R5C_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter benchmark
R5C_RESPONSE=1 swift test -c release -Xswiftc -enable-testing --filter responseProbe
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
