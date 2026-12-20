# Changelog

## 0.3.0 – 2026-12-20

Photo control over USB-C has been tested with a real R5 C. This version builds on it. The new functions have been tested with the simulator and with calculated RAW files, not yet with the camera.

- **Continuous shooting:** a second button next to the release, or the release itself, shoots for as long as you hold it
- **Exposure brackets** with 3 to 15 photos in steps of a third to three stops, in manual exposure and in Av, Tv and P, merged to a natural **HDR** picture and, if you like, a 32-bit OpenEXR file
- **Focus brackets** over a range you mark with its near and far end, merged to one picture that is sharp everywhere, with correction of lens breathing
- **Long exposures** in BULB with a countdown, and **interval series** with long exposures, start delay, time-lapse movie or star trails as a result
- **Filmstrip, grid and series view:** series stay together, RAW and JPEG are one entry, stars and rejecting with single keys, saved as XMP next to RAW files
- Photos taken with the button on the camera are copied too (not yet tried, the simulator has no such button)
- Photos go to the card from the first moment, also if the button on the camera is pressed before the app has taken one
- **View** and **Shooting** menus
- Connecting over USB waits until macOS lets go of the camera
- With formats that the camera driver does not know by name, the second file of RAW+JPEG is no longer missed
- The connection report also covers USB
- The About window names the author and links to the project

## 0.2.0 – 2026-12-20

Control in VIDEO mode and everything around it. Built after the interface of related Canon cameras and tested against a simulated one, not yet with an R5 C.

- **Control over the WFT-R10:** recording, shutter angle, ISO and base ISO, iris, white balance, focus, with the recording state, timecode and cards reported by the camera
- **PHOTO or VIDEO:** a colored bar shows the side of the camera, with a guide for turning the switch, and a new start screen
- **Cinema Setup:** studio standards for angle, base ISO and white balance, flicker-free angles, a checklist for the camera's menus, slate and camera report
- **Canon Log 3:** false color, marks in the waveform and a built-in viewing LUT
- **Canon's Browser Remote page** inside the app, and a connection report for firmware the app does not know yet
- The video simulator has the settings of the R5 C in VIDEO mode

## 0.1.1 – 2026-12-19

- The disk image has its own icon and a window that shows what to do
- The app is also available as a ZIP file
- The library sources are in one file, so the app is easier to find in the release

The app itself has not changed.

## 0.1.0 – 2026-12-19

First public version. Tested with the built-in simulator, not yet with a real camera or capture card.

- **Monitoring:** RGB parade, waveform, vectorscope, histogram, audio meters, zebra, focus peaking, false color, LUTs, 16–235 correction
- **Framing:** guides, safe areas, desqueeze, mirroring, zoom, clean output window
- **Compare:** freeze, stills and a wipe against any photo of the session
- **Recording on the Mac:** HEVC or ProRes 422 LT with sound
- **Photo control over USB:** settings, release, copying RAW and JPEG, focus stacks, exposure brackets, intervals
- **Simulator:** a studio set with depth of field, noise and real stops, so you can try everything without a camera
- **Help:** full manual and 57 known R5 C issues with sources
