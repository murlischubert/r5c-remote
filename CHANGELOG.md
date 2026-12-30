# Changelog

## 1.0.0 – 2026-12-30

What should time do? All special recording modes of the R5 C, and an open door for other cameras. Everything for the R5 C has been tested with a real one. Nikon, Sony and Fujifilm have been tested with imitated cameras only.

- **Tested with a real EOS R5 C:** every function for this camera, those of 0.9.0 and the new camera driver included, in PHOTO and in VIDEO (Cinema)
- **Slow & Fast Motion** replaces the workflow Slow Motion and begins with six answers: slow motion, fast motion, interval, frame by frame, pre-recording and continuous recording
- **Every speed of the manual**, from 1 to 120 frames per second, for each format, sensor mode and frame rate. Before, only the common ones for slow motion were there
- **A planner for fast motion and intervals:** say how long the event lasts and how long the clip should be, and the app works out the rest
- **Frame by frame:** the red button presses for you, and all frames count as one take
- **The app notices a wrong mode:** the camera reports which recording mode it is in, and the app warns before the clip
- **Every workflow keeps its own mode**, and pre-recording and continuous recording can also be chosen for scenes, interviews and events
- **Camera report:** a new column names the recording mode of every clip
- **No dead ends:** if a format has no slow or fast speed, the app says so and shows the choices that lead out of it
- **Names as on the camera:** the menu for the speed is called Slow & Fast Frame Rate
- **Fixed:** at slow rates, the suggested shutter angle under mains light was far too small
- **Nikon, Sony and Fujifilm, as an experiment:** settings, release, photos on the Mac, live view, and series that need no more than that. Bursts, BULB, focus series and focusing by a click stay with Canon EOS. If you have one of these cameras, [tell us what works](https://github.com/murlischubert/r5c-remote/issues/new?template=new-camera.yml)
- **The R5 C always comes first:** if several cameras are connected, the app takes the R5 C. Nothing changes for it
- **No photo gets lost on the way:** some cameras of other brands hand a photo over only once. The app saves it at once, and brings it later if your folder is full or protected

## 0.9.0 – 2026-12-30

Focus. A new camera driver, and with it a live view that works like the screen of the camera. The driver and everything that needs it have been tested in the simulator and with imitated cameras, not yet with a real one.

- **Focus by a click:** switch on Focus below the picture (⌥⌘K) and click in the live view. The camera moves its focus point there and focuses. In Stop Motion and Scan Film, the next photos keep this focus
- **Focus frames of the camera:** white where it looks, green when it is sharp, blue while it follows, as on its own screen
- **Subject to detect and eye detection** can be set on the Mac, next to the picture
- **Shutter mode:** the app shows and sets mechanical, first curtain or electronic, and suggests what suits flash, macro, film and night
- **Focus bracket by the camera:** one release, and the camera takes the whole series by itself, much faster than over USB. The app keeps the photos together and merges them. If focus bracketing is switched on in the menus of the camera, the photos of each release stay together too
- **New camera driver:** the development version of libgphoto2 of 2026-12-30, with more than 500 changes since the last release. Photos of the EOS R5 Mark II should now reach the Mac, photos without autofocus are taken by the driver itself, and the screen of the camera comes back after live view
- **Cameras:** the list says for every model what to expect from the new driver. EOS R5 Mark II, R6 Mark II, M50 Mark II and others now have the names on their bodies
- **Second copy:** every new photo, still and recording also goes to a folder on another disk, is read back and compared. If the drive is missing, the photos wait, also over a restart
- **File names:** client, date and running number, the same for RAW and JPEG of one photo
- **Updates:** one click loads the new version into Downloads, compares it with GitHub's checksum and opens it. Nothing is installed by itself
- **Fixed:** if the camera answered that it is busy while the shutter was open, the app could have released a second time and lost the first photo. Found with a new test that runs the real driver against an imitated camera, never seen with a real one. Now the app only tries again while the shutter is certainly closed
- **If the camera cannot focus**, the app now says so instead of “Unspecified error”
- **Fixed:** clicks of the spot meter and of Pick Film Base were lost when the button was held for longer than a second, or when the app was busy
- **Shortcuts:** seven actions for Apple's Shortcuts app, and with it for Siri and Stream Deck
- **Studio & Portrait** opens every new photo large in the viewer from the start. The switch is in the step Shoot, and ⌘L returns to the live picture

From a review of the whole app before this release. All of these were there before 0.9.0:

- **Fixed: half a photo could count as copied.** If the disk or the camera failed in the middle of a file, the driver said that all was well. Now every copy is compared with the size the camera names, and a part is not kept
- **Photos that are only on the card:** if copying fails, for example because the folder is protected or its drive is gone, the app says so after the series. Copy Again above the filmstrip fetches all of them, and the app asks before it quits
- **A shortcut that is held down** no longer releases, starts, stops or deletes again and again
- **Quitting or closing the window** during a series or a recording on the Mac asks first
- **Numbers** can be typed with a comma as well as a point. Before, 2,5 became 2. Numbers that make no sense are refused, and a very large one can no longer end the app
- **Movies from photos:** a photo that cannot be read no longer costs the whole movie. The one before stays in its place, and the app names the gaps. A series that ends early, for example because the card is full, still makes its movie
- **Unplugging a microphone** no longer ends the recording of a capture card
- **Movies recorded with other cameras** stay on the card. Copying them over USB held up everything else, and was cut off after two minutes
- **Bursts and focus brackets by the camera** no longer lose their last photos from the series if the Mac was busy for a moment while they arrived
- **Stars in a protected folder:** the app says that they cannot be saved
- **Save Positive** no longer replaces a .cube file with the same name
- **Star keys, arrows and delete** also work with Caps Lock on
- **File names** use the Gregorian year on Macs with another calendar

## 0.8.1 – 2026-12-30

Fixes from a review of 0.8.0.

- **Fixed: clicks on the scopes could hang.** With thousands of photos in the folder, each click took half a second or more, because the menu bar compared every photo with all others. Zoom, range and LUT of the vectorscope now only draw the vectorscope again
- **Fixed: a preset or Apply All could still be changing the camera while a series or a clip had already begun.** Now neither can begin before all settings are there
- **Fixed: one photo is one release, always.** If the camera takes a photo without autofocus but does not announce it, the app no longer presses the release a second time
- **Fixed: the color temperature could not be typed.** Every digit was corrected at once
- **Less work for the Mac:** the clock during a recording, the timecode and the spot meter no longer lay out the whole window. The load of the main thread during a clip fell from 38% to 11%
- **Following the light:** the exposure stays within an interval that was typed by hand, and does not flicker if the ISO of the camera only has whole steps
- **Night:** your own number of photos, pause and delay stay when the camera reports something, for example its battery. Above 30 seconds in M, the app now says that BULB is needed
- **Stop Motion:** a look at another workflow no longer ends the movie, the last frame shines through again after a restart, and the first frame of a new movie focuses. Frames are taken in single shooting, whatever drive mode is set
- **Focus Again with the Next Photo:** for another roll of film, or after moving the camera
- **Delivering:** one damaged file no longer stops the rest, and photos that were recorded on both cards are delivered once, as the larger file. A protected folder is refused at once
- **Plans:** the series settings of 0.7.0 are kept under All Tools, and no workflow inherits the plan of the one before. The speed of Slow Motion stays in Slow Motion, and the signal of a capture card stays in Monitor
- **Keys:** arrows, stars and X work for a photo that is open in the viewer, and the arrow keys work in the filmstrip
- **Movies in the viewer:** a double-click plays, and spot meter and Grab Still no longer measure the live picture behind the movie
- **Clipped** is measured in the signal, also while the waveform shows the picture with its LUT
- **Tall scopes** no longer push the picture and the status bar out of a small window
- **⌘K** also finds deleting, rotating, disconnecting, updates and more

## 0.8.0 – 2026-12-29

The app begins with the job.

- **What are you shooting?** The first page has 15 workflows, sorted by the switch of the camera: nine for PHOTO, four for VIDEO (Cinema), and two for both. All Tools is the app without a guide
- **Guide:** each workflow shows its steps in the order of the work, every step with the controls it needs. The window only has the tools, aids and the main button that the job uses. Everything else is under More, in the menus and in the search
- **Suggestions:** the settings of the camera are compared with what suits the job. Each suggestion says why, and can be set with one click or refused with Keep
- **Exposure in M:** the app reads the live view and names the shutter speed that uses the sensor better
- **Planners:** time-lapse from the length of the event and the movie, the longest exposure for stars with the NPF rule and the pixels of the R5 C, star trails by their length, exposures with dark filters, and the number of photos for a focus stack, as far as the marked range allows it
- **Following the light:** at sunset, a time-lapse in M moves its exposure along, a third of a stop at a time
- **Even light:** movies can lose the jumps of brightness from photo to photo, while slow changes stay
- **Stop motion:** the last frame shines through the live view, or can be seen while a button is held. Play shows the scene at the speed of the movie, rejected frames are left out, and an animation can go on the next day. Movies from other series leave rejected photos out too
- **Keep the focus:** photos that belong together are taken without focusing again, and stars never with autofocus
- **Overlay:** a layout, a logo or an older photo over the live view, with transparency
- **Log and HDR:** Canon Log 3, PQ and HLG with C.Gamut, BT.2020 and BT.709, BT.709 Wide DR and BT.709 Standard, as in the menus of the R5 C, with a viewing LUT for log and HDR
- **Scopes:** waveform in percent, 10-bit codes, nits or stops, the brightest part of the picture as a number, histogram in stops. The vectorscope has a colored trace, 2 and 4 times zoom, shadows, middle or highlights only, an outline and marks for 100%, and measures the picture with its LUT
- **Spot meter:** any place in percent, stops and nits, and how far skin is from its line
- **False color in stops, and a second zebra** for light, medium or dark skin
- **Slow & Fast Motion** in the project: only the speeds that format and sensor mode have, with a note where autofocus does not work, the right shutter angle and the menus of the camera
- **Camera presets:** all settings under a name
- **Delivering photos:** originals or JPEG for a client, without overwriting anything, and without place and serial numbers if you like
- **Finding functions:** ⌘K searches everything, also in your own words. ⌘T leaves only the picture
- **Frame guides** for photographers: 4:5, 3:4, 3:2 and A4
- **Sound for recordings of the live view:** from a microphone of the Mac. Not tried yet
- **Fixed:** a grabbed still was shown with the LUT applied twice, and photos were shown through a LUT for log while the switch was on VIDEO (Cinema)
- **Fixed:** for slides, the app asked for the clear edge of the film. Unexposed slide film is black, so it now asks for the bare light table
- **Fixed:** the base ISO of BT.709 Standard is 160 and 640, and Relay Recording does not work with RAW. Both follow the manual of the camera now
- **Fixed:** in false color, “Skin” for Rec.709 was too low. The band is one stop above middle grey now, as in the other signals
- **Fixed:** the help could open at the wrong place when the Mac was busy
- **Fixed:** names on the start screen were cut off, and comparing with a photo of another shape shows both at the same size

## 0.7.0 – 2026-12-25

Negatives and slides on a light table.

- **Scan film:** a new tool for color negatives, black and white negatives and slides, photographed with the switch on PHOTO. Not tried with real film yet
- **Positive live view:** the negative on the table appears as a finished picture before the release. Scopes, zebra and false color show the light on the sensor or the positive, as you choose
- **Films:** density curves of 22 films of Kodak, Fujifilm and Agfa from their data sheets, a correction for Kodachrome, and general profiles for everything else
- **Developing:** film base, automatic crop, straightening, contrast curves, tone, color balance, color separation, toning, and mirroring for film photographed from the back. The photo stays as it is, and the recipe is kept in the folder's record
- **Rolls:** settings for all marked photos, black, white and color measured over a whole roll, and recipes with names
- **Saving:** JPEG or 16-bit TIFF in sRGB, Display P3 or Adobe RGB, a .cube LUT, and tone curves for Lightroom and Camera Raw as XMP. XMP files of other programs are never replaced. Not tried in Lightroom yet
- **HDR from RAW files:** deep shadows are read in exact proportion to the light. Before, the standard settings of the RAW converter of macOS made them a little too dark. Found with a calculated RAW file, not tried with photos of the camera yet
- **Simulator:** shows its set on the chosen negative film

## 0.6.4 – 2026-12-25

Fixes from a review of the whole app.

- **Movies in the viewer:** going from one movie straight to the next shows it. Before, the viewer stayed empty
- **Settings:** two quick changes of the same setting no longer bring the message that the camera did not take the first one
- **Photos after formatting the card:** if the camera starts its numbers again, the new photos are listed and copied. Before, a photo with a name from earlier in the same connection stayed on the card without a word. Within ten minutes, the same name still counts as the same photo. Not tried with the camera yet
- **Network address:** a mistyped port such as :80800 no longer ends the app. Connect stays grey until the address is possible
- **Damaged files:** impossible numbers in the metadata of a photo or in an XMP file no longer end the app
- **Connection report:** a long session keeps its beginning and its end. Before, everything after 3000 entries was missing, and with it the error that the report was saved for
- **Focus bracket:** if a series fails and the focus cannot return either, the marks for the near and far end are cleared, because they no longer fit
- **Stills and recordings** that were moved away in the Finder and put back show up again without a restart
- **Sleep:** the Mac may sleep again after the last merge or movie is done
- **Free space** in the Session tool is up to date after new photos and recordings
- **USB:** a file that the camera has announced is not forgotten when the next question fails

## 0.6.3 – 2026-12-22

A click on the release stays one photo.

- **Release:** a click stays one photo, also when the app was busy and saw the end of the click only after the time that makes a press a hold. Before, it could start continuous shooting
- **Help in the app** jumps straight to the topic of a message instead of scrolling there
- **Project page and online help:** copy buttons next to the Terminal commands

## 0.6.2 – 2026-12-22

Fixes for the update note, and help when macOS calls the app damaged.

- **Update note fixed:** after Check for Updates…, a skipped version no longer comes back in the top bar. The note is kept across launches only while the daily check is on, so it cannot go out of date. Turning the daily check on looks at once. Show Download always opens the page of the latest release
- **Help:** what to do if macOS calls the app damaged

## 0.6.1 – 2026-12-21

Tested at the R5 C, no Canon software, and news of new versions.

- **Tested with an R5 C:** the functions in PHOTO over USB, from locked settings and the live view to movies from series, the photo browser and the monitoring tools. The project page and the manual now say so. Control in VIDEO (Cinema), the HDMI picture and capture cards are still untested with the camera
- **No Canon software needed:** the camera talks to one program at a time, so EOS Utility and EOS Webcam Utility can block it. Before connecting over USB, the app names them if they are running, also EOS Webcam Utility, which runs without a window. The manual explains how to turn them off. The warning has not been tried with Canon's programs yet
- **Updates:** R5C Remote › Check for Updates… asks GitHub for the latest version. Check for Updates Automatically does this once a day, only if you turn it on. A new version found that way shows as a small note at the top right of the window, never as an interruption, and nothing is installed by itself. GitHub sees the request and your IP address, no account and no identifier
- The About window names the developer

## 0.6.0 – 2026-12-21

Movies from photos, and more help with series.

- **Fixed:** an exposure bracket with 15 photos or a focus bracket with 10 ended with an error message, although all photos were taken. After many photos the camera keeps writing to its card for a while and refuses commands. The app now waits up to 90 seconds before it puts back the exposure or the focus, and a complete series is never reported as failed; it is merged in any case. Live view no longer gives up during long series either
- **Movies from series:** every series in PHOTO can become a movie on this Mac. A time-lapse from an interval series, a stop-motion movie from a burst, a focus pull from a focus bracket, an exposure ramp from an exposure bracket. As HEVC, ProRes 422 or ProRes 422 HQ, from 1 to 60 fps, in HD, UHD or 8K, as taken, reversed or there and back. Automatically after a series, or later with Make Movie… in the context menu
- **Movies play in the viewer,** next to the photos
- **Space:** before a movie or a merged picture is written, the app checks the free space of the disk it goes to. Photos are no longer copied when the disk is almost full
- **Help for series:** every section of Bracketing & Series says in its (i) which camera modes it needs and what works best. Below the settings, the tool says what keeps a series from starting, and gives tips where another setting usually works better
- An exposure bracket that does not fit into the exposure compensation of the camera says how many photos would fit, for example 7 at 1 EV in P
- Every explanation names the unit of its value. Exposure compensation is shown as “+⅓ EV”, long shutter speeds as “30 s”, and Auto Power Off as “10 min”
- New page on the project site: Movies in PHOTO

## 0.5.1 – 2026-12-21

Clear words for the two sides of the camera.

- The switch position VIDEO is called **VIDEO (Cinema)** everywhere: in the app, in tooltips, in the manual and on the project page
- What the camera records in VIDEO (Cinema) is always a **clip**. What the app records is always a **recording on this Mac**
- **Filming in PHOTO:** the R5 C records no movies in PHOTO. The app records its live view over USB on the Mac, while you keep taking photos. The manual and the project page now describe this as a function of its own, tested with an R5 C
- The tooltip of the Mac button says what it records, and what to choose first if there is no picture

## 0.5.0 – 2026-12-21

The Camera tool shows what the camera really allows.

- **Locked settings:** what the camera decides itself in its exposure mode is shown with a lock, for example the shutter speed in Av, and says why. Lists with a single value are locked too
- **Refused values:** if the camera does not take a value, the app says so, keeps showing the real one, and greys the refused value out until the mode changes
- **Live view and exposure:** the app notices when the live view keeps its brightness although the exposure changed by a stop or more, and explains Exposure simulation on the camera
- **(i) next to every setting and function,** with what it does and why it may not be available
- Internal entries of the camera driver, such as custom function codes and raw numbers, are no longer shown. With the R5 C, only the exposure modes of its manual are offered
- The simulator has the modes Fv, P, Tv, Av, M and BULB, and exposure compensation
- The manual explains live view and exposure simulation, flash, and what the Camera tool shows

## 0.4.0 – 2026-12-20

Bursts, brackets, merging and long exposures of version 0.3.0 have now been tested with a real R5 C. This version makes the filmstrip and the grid a photo browser.

- **Days and folders:** the app shows all photos of the day, not only those since it was opened. The grid lists every earlier day, and File › Open Folder… shows any other folder
- **Series last:** brackets, bursts and interval series are still together when you open a folder again, and can be merged later. Series from earlier versions are found by capture time; photos can also be grouped by hand
- **Deleting** of photos and whole series, with RAW, JPEG and XMP. Everything goes to the Trash and comes back with ⌘Z. The camera's card is never touched, not even in a card reader
- **Stars** are below every photo in the filmstrip and the grid, can be clicked, and are kept for JPEG files too. Stars inside JPEG files and from XMP files of other programs are shown
- Select several photos with ⌘ and ⇧ to judge, turn or delete them together
- **Fixed:** after turning the camera, the EOS R5 C writes the old position into the first photo of a series. Such series could not be merged (“The photos have different sizes”), and the photo was shown on its side. The app now corrects this
- Photos can be turned by hand. For RAW files, other programs learn about it through the XMP file
- Merged pictures are saved in the folder of their photos, also for series from another day
- A series that goes on after midnight stays in one folder
- If camera numbers start again on the same day, RAW and JPEG of a new photo get the same new name
- New **Photo** menu
- The manual and the project page list which other Canon EOS cameras can be expected to work, with their limits

In folders with photos the app now keeps a hidden file named `.r5c-remote.json` with series and stars.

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
