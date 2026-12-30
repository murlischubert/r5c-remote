/// Short explanations of camera settings, shown behind the (i) next to each one.
public enum SettingHelp {
    public static func text(for key: SettingKey) -> String? { texts[key.rawValue] }

    private static let bracketing = "Focus bracketing done by the camera itself: after one release, it moves the focus toward infinity from photo to photo. Shots is a number of photos from 2 to 999, Increment the distance between them from 1 (narrow) to 10 (wide). While In camera is on, every release becomes such a series, and the app keeps its photos together. The Focus Bracket in Bracketing & Series sets all of this by itself."
    private static let owner = "Written into every photo the camera takes."

    static let texts: [String: String] = [
        // PHOTO mode, names of libgphoto2
        "autoexposuremodedial": "The position of the mode dial on the camera. It can only be changed on the camera.",
        "autoexposuremode": "Exposure mode. M: you set shutter speed, aperture and ISO. Av: you set the aperture, the camera the shutter speed. Tv: the other way round. P: the camera sets both. Fv: any of them. BULB: the shutter stays open while the release is pressed. A+: the camera decides everything. On the EOS R5 C, the MODE button changes it too.",
        "iso": "Sensitivity of the sensor, as an ISO number. Each doubling brightens the photo by one stop and adds noise. With Auto, the camera chooses, and in M the brightness then stays the same when you change shutter speed or aperture.",
        "shutterspeed": "How long the shutter stays open. Each halving makes the photo one stop darker and freezes motion better. For more than 30 seconds, use BULB. Values are seconds: 1/125 is a 125th of a second, 0.5 half a second.",
        "aperture": "The opening of the lens. Higher numbers make the photo darker and the zone of sharpness deeper. The values are f-numbers and depend on the lens.",
        "exposurecompensation": "Makes the automatic exposure brighter or darker, in stops (EV) and thirds of a stop: +⅓ EV lets in about a quarter more light, −1 EV half as much. Works in Fv, P, Tv and Av, and in M only with ISO on Auto.",
        "meteringmode": "How the camera measures the light: evaluative for the whole picture, partial and spot for a small area in the middle, center-weighted in between.",
        "aeb": "Exposure bracketing done by the camera itself. The Exposure Bracket in Bracketing & Series works without it and can merge the photos to HDR.",
        "focusmode": "One Shot focuses once and holds the focus. AI Servo follows moving subjects. Manual focus is chosen with the switch on the lens, which the app cannot see.",
        "afmethod": "The area the camera uses for focusing.",
        "subjectdetection": "What the camera looks for when it chooses the subject itself: people, animals or vehicles. It works with the AF areas that search for a subject, such as face and tracking, and the zones. None: the camera decides without a preference.",
        "eyedetection": "Focuses on the eyes of people and animals when it finds a face.",
        "continuousaf": "Keeps focusing all the time, also before you press the release. Uses more battery.",
        "focusbracketing": bracketing, "focusbracketingshots": bracketing, "focusbracketingincrement": bracketing, "focusbracketingsmoothing": bracketing, "focusbracketingcomposite": bracketing,
        "drivemode": "Single takes one photo per press. The continuous modes keep shooting while the release is held: High speed + up to 12 photos per second, High speed about 8, Low speed about 3. The burst button of the app chooses one of them by itself.",
        "shuttertype": "Mechanical, electronic first curtain, or electronic. The first curtain avoids most vibrations. Mechanical is better for short times with the lens wide open, because soft backgrounds can look cut off otherwise. The electronic shutter is silent and fast, but it ends at 0.5 s, moving subjects can look bent, and flash and exposure bracketing by the camera do not work with it.",
        "silentshutter": "Shoots without sound, with the electronic shutter. Moving subjects can look bent, and flash does not work.",
        "whitebalance": "Adapts the colors to the light. RAW files keep all colors, so it can still be changed later.",
        "colortemperature": "Color temperature of the light in kelvin, used when the white balance is set to K. Higher values make the photo warmer.",
        "whitebalanceadjusta": "Shifts the white balance toward blue or amber, in the steps of the camera. One step is about 5 mired.",
        "whitebalanceadjustb": "Shifts the white balance toward magenta or green, in the steps of the camera. One step is about 5 mired.",
        "picturestyle": "Color, contrast and sharpness of JPEG photos and of the live view. RAW files keep the original data.",
        "colorspace": "sRGB for screens and the web, Adobe RGB for print. Applies to JPEG files.",
        "alomode": "Auto Lighting Optimizer: brightens dark parts and raises contrast in JPEG files by itself.",
        "highisonr": "Noise reduction at high ISO, for JPEG files.",
        "imageformat": "File type and size: RAW, the smaller cRAW, JPEG, or RAW and JPEG together, which the app shows as one photo.",
        "imageformatsd": "File type for the SD card.",
        "imageformatcf": "File type for the CFexpress card, which libgphoto2 calls CF.",
        "aspectratio": "Crops photos to another shape, given as width to height. RAW files keep the whole sensor.",
        "ownername": owner, "artist": owner, "copyright": owner,
        "nickname": "Name of the camera, shown by other devices.",
        "autopoweroff": "The camera switches itself off after this time without use. The camera gives it in seconds; the app shows seconds and minutes. Turn it off for long series. Some cameras also list 0 or 4294967295; one of them means off, which one depends on the camera.",
        "batterylevel": "Charge of the battery in percent, as the camera reports it.",
        "lensname": "The lens on the camera.",
        "availableshots": "How many more photos fit on the card, as estimated by the camera.",
        "shuttercounter": "How many photos the camera has taken.",
        "deviceversion": "Firmware of the camera.",
        // VIDEO mode, names of the Browser Remote
        "shuttermode": "How the shutter is given: as an angle in degrees, which stays right when the frame rate changes, as a speed in fractions of a second, or off.",
        "isomode": "Sensitivity as an ISO number, or as gain in decibels (dB).",
        "baseiso": "The base sensitivity of the dual-gain sensor. With Canon Log 3 and RAW, 800 and 3200 give the full dynamic range, with BT.709 Wide DR, PQ and HLG 400 and 1600, with BT.709 Standard 160 and 640.",
        "irismode": "Manual iris, or automatic iris done by the camera.",
        "aeshift": "Makes the automatic exposure in VIDEO (Cinema) brighter or darker, in stops (EV).",
        "colorcompensation": "Shifts the white balance toward green or magenta, in the CC steps of the camera, from −20 to +20.",
        "fullauto": "The camera sets exposure and color by itself.",
        "custompicture": "The look the camera records with, for example Canon Log 3 or BT.709.",
        "facedetection": "Focuses on faces it finds in the picture.",
    ]
}
