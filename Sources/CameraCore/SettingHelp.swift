/// Short explanations of camera settings, shown behind the (i) next to each one.
public enum SettingHelp {
    public static func text(for key: SettingKey) -> String? { texts[key.rawValue] }

    private static let bracketing = "Focus bracketing done by the camera itself. The Focus Bracket in Bracketing & Series works without it and can merge the photos on the Mac."
    private static let owner = "Written into every photo the camera takes."

    static let texts: [String: String] = [
        // PHOTO mode, names of libgphoto2
        "autoexposuremodedial": "The position of the mode dial on the camera. It can only be changed on the camera.",
        "autoexposuremode": "Exposure mode. M: you set shutter speed, aperture and ISO. Av: you set the aperture, the camera the shutter speed. Tv: the other way round. P: the camera sets both. Fv: any of them. BULB: the shutter stays open while the release is pressed. A+: the camera decides everything. On the EOS R5 C, the MODE button changes it too.",
        "iso": "Sensitivity of the sensor. Each doubling brightens the photo by one stop and adds noise. With Auto, the camera chooses, and in M the brightness then stays the same when you change shutter speed or aperture.",
        "shutterspeed": "How long the shutter stays open. Each halving makes the photo one stop darker and freezes motion better. For more than 30 seconds, use BULB.",
        "aperture": "The opening of the lens. Higher numbers make the photo darker and the zone of sharpness deeper. The values depend on the lens.",
        "exposurecompensation": "Makes the automatic exposure brighter or darker, in thirds of a stop. Works in Fv, P, Tv and Av, and in M only with ISO on Auto.",
        "meteringmode": "How the camera measures the light: evaluative for the whole picture, partial and spot for a small area in the middle, centre-weighted in between.",
        "aeb": "Exposure bracketing done by the camera itself. The Exposure Bracket in Bracketing & Series works without it and can merge the photos to HDR.",
        "focusmode": "One Shot focuses once and holds the focus. AI Servo follows moving subjects. Manual focus is chosen with the switch on the lens, which the app cannot see.",
        "afmethod": "The area the camera uses for focusing.",
        "continuousaf": "Keeps focusing all the time, also before you press the release. Uses more battery.",
        "focusbracketing": bracketing, "focusbracketingshots": bracketing, "focusbracketingincrement": bracketing, "focusbracketingsmoothing": bracketing, "focusbracketingcomposite": bracketing,
        "drivemode": "Single takes one photo per press. The continuous modes keep shooting while the release is held: High speed + up to 12 photos per second, High speed about 8, Low speed about 3. The burst button of the app chooses one of them by itself.",
        "shuttertype": "Mechanical, electronic first curtain, or electronic. The electronic shutter is silent and fast, but moving subjects can look bent, and flash and exposure bracketing by the camera do not work with it.",
        "silentshutter": "Shoots without sound, with the electronic shutter. Moving subjects can look bent, and flash does not work.",
        "whitebalance": "Adapts the colours to the light. RAW files keep all colours, so it can still be changed later.",
        "colortemperature": "Colour temperature of the light in kelvin, used when the white balance is set to K. Higher values make the photo warmer.",
        "whitebalanceadjusta": "Shifts the white balance towards blue or amber.",
        "whitebalanceadjustb": "Shifts the white balance towards magenta or green.",
        "picturestyle": "Colour, contrast and sharpness of JPEG photos and of the live view. RAW files keep the original data.",
        "colorspace": "sRGB for screens and the web, Adobe RGB for print. Applies to JPEG files.",
        "alomode": "Auto Lighting Optimizer: brightens dark parts and raises contrast in JPEG files by itself.",
        "highisonr": "Noise reduction at high ISO, for JPEG files.",
        "imageformat": "File type and size: RAW, the smaller cRAW, JPEG, or RAW and JPEG together, which the app shows as one photo.",
        "imageformatsd": "File type for the SD card.",
        "imageformatcf": "File type for the CFexpress card, which libgphoto2 calls CF.",
        "aspectratio": "Crops photos to another shape. RAW files keep the whole sensor.",
        "ownername": owner, "artist": owner, "copyright": owner,
        "nickname": "Name of the camera, shown by other devices.",
        "autopoweroff": "The camera switches itself off after this time without use. Turn it off for long series.",
        "batterylevel": "Charge of the battery, as the camera reports it.",
        "lensname": "The lens on the camera.",
        "availableshots": "How many more photos fit on the card, as the camera estimates it.",
        "shuttercounter": "How many photos the camera has taken.",
        "deviceversion": "Firmware of the camera.",
        // VIDEO mode, names of the Browser Remote
        "shuttermode": "How the shutter is given: as an angle, which stays right when the frame rate changes, as a speed, or off.",
        "isomode": "Sensitivity as ISO or as gain in dB.",
        "baseiso": "The base sensitivity of the dual-gain sensor. With Canon Log 3 and RAW, 800 and 3200 give the full dynamic range, with BT.709 400 and 1600.",
        "irismode": "Manual iris, or automatic iris done by the camera.",
        "aeshift": "Makes the automatic exposure in VIDEO (Cinema) brighter or darker.",
        "colorcompensation": "Shifts the white balance towards green or magenta, in CC steps.",
        "fullauto": "The camera sets exposure and colour by itself.",
        "custompicture": "The look the camera records with, for example Canon Log 3 or BT.709.",
        "facedetection": "Focuses on faces it finds in the picture.",
    ]
}
