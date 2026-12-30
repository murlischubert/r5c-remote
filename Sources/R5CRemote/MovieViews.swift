import AVKit
import CameraCore
import Merging
import SwiftUI

/// Frame rate, format, size and order of a movie from photos.
struct MovieChoices: View {
    @Binding var settings: MovieSettings

    var body: some View {
        Row(label: "Frame rate", info: "Photos per second in the movie, in frames per second (fps). 24 or 25 fps look like film. 12 fps is the classic speed of stop motion, where each picture is held for two frames of a 24 fps movie. 1 to 6 fps show each photo for a moment.") {
            Picker("Frame rate", selection: $settings.framesPerSecond) { ForEach(MovieSettings.frameRates, id: \.self) { Text("\($0) fps").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Format", info: "HEVC with 10 bits makes small files that play everywhere on Apple devices. ProRes 422 is made for editing, ProRes 422 HQ keeps more for color grading. ProRes files are about five times larger.") {
            Picker("Format", selection: $settings.format) { ForEach(MovieSettings.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Size", info: "The photos are fitted into this size and keep their shape. HD is 1920 × 1080 pixels, UHD 3840 × 2160, 8K 7680 × 4320; for upright photos the other way round. 8K needs a lot of space and time.") {
            Picker("Size", selection: $settings.size) { ForEach(MovieSettings.Size.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Order", info: "As taken plays the photos in the order of the series. There and back plays them forward and backward again, for example a focus pull from front to back and back to the front, and can loop without a jump.") {
            Picker("Order", selection: $settings.order) { ForEach(MovieSettings.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        SwitchRow("Even out the light", info: "Takes out small jumps of the brightness from photo to photo, by at most one stop (EV). Slow changes such as a sunset stay. Not for exposure brackets, because their photos are meant to differ.", isOn: $settings.evensLight)
    }
}

/// Make Movie… for one series.
struct MovieSheet: View {
    let model: AppModel
    @State var request: AppModel.MovieRequest
    @Environment(\.dismiss) private var dismiss

    private var frames: Int { request.settings.order.frames(request.photos).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make \(AppModel.MergeRecipe.movieTitle(request.kind).capitalized) Movie").font(.system(size: 15, weight: .semibold))
            Text("\(request.photos) photos become a movie on this Mac. Every photo is one frame, and the originals stay as they are.").font(Theme.label).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) { MovieChoices(settings: $request.settings) }
            Row(label: "Length", info: "Number of frames divided by the frame rate, in seconds.") {
                Text("\(frames) frames · \((Double(frames) / Double(request.settings.framesPerSecond)).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US")))) s").font(Theme.value)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Make Movie") { model.makeMovie(request) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 380).preferredColorScheme(.dark)
    }
}

/// A movie in the viewer, with the usual controls of macOS.
struct MoviePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = player
        // Who has started it wants to stop it with the space bar. Whoever only steps past it keeps the arrow keys for the next photo.
        if player.rate > 0 { Task { if !(view.window?.firstResponder is NSText) { view.window?.makeFirstResponder(view) } } }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        guard view.player !== player else { return }
        view.player = player
        if player.rate > 0, !(view.window?.firstResponder is NSText) { view.window?.makeFirstResponder(view) }
    }
}

/// What a series needs in each mode of the camera, and what works best. Behind the (i) of each section.
enum SeriesTips {
    static let burst = """
        Shoots while the burst button or the release is held: up to 12 photos per second in High speed +, about 6 to 8 in High speed and 3 in Low speed, and up to 20 with the electronic shutter. With the WFT-R10 on the camera, 12 are not possible.

        Modes: every mode works. In BULB, holding the release makes one long exposure instead of a burst.

        Tips: a short shutter speed keeps motion sharp. RAW fills the buffer of the camera sooner than JPEG, and the camera then gets slower. cRAW is smaller. A burst also makes a stop-motion movie: 12 photos per second at 12 fps look like animation.
        """
    static let exposureBracket = """
        Photos from dark to bright, merged on this Mac to one HDR picture.

        M: the app changes the shutter speed, as far as the speeds of the camera reach. Needs a fixed ISO.
        Av and Fv: the app changes the exposure compensation, and the aperture stays. On the EOS R5 C it reaches ±3 EV: with 1 EV steps at most 7 photos, with ⅓ EV steps 15.
        Tv and P: also exposure compensation, but the camera may change the aperture.
        BULB and A+: not possible.

        Tips: a tripod. Three photos 2 EV apart cover most scenes, five to seven for the sun in the picture. A low, fixed ISO. On a tripod, turn off image stabilization.
        """
    static let focusBracket = """
        Photos with the focus moved a little each time, merged on this Mac to one picture that is sharp from front to back.

        Modes: every mode works. M with a fixed ISO keeps the brightness the same in all photos. BULB makes no sense here. The lens needs autofocus, with its switch on AF.

        Tips: a tripod and a subject that does not move. f/5.6 to f/8 is a good start; much smaller apertures cost detail. Rather more photos with a smaller step than too few. A settle time of 0.5 to 1 s lets vibrations die down. A focus bracket also makes a focus pull movie.
        """
    static let longExposure = """
        One photo with a long exposure, started after a delay.

        Modes: up to 30 seconds in M, Tv and Fv, with the speeds of the camera. Longer in BULB, where the app opens and closes the shutter. Not in Av, P and A+, where the camera chooses the speed.

        Tips: a tripod and a start delay of 2 s or more. With long exposure noise reduction, the camera needs the same time again before the photo appears. For stars as points, the workflow Night & Long Exposure works out the longest time for your lens.
        """
    static let interval = """
        Photos at regular times, for time-lapse, astro and star trails.

        Modes: every mode works. Long exposures need M, Tv or Fv, and BULB for more than 30 seconds.

        Tips for a time-lapse: M with a fixed ISO, a fixed white balance and manual focus, so the movie does not flicker. As a start for the interval: fast clouds 1 to 3 s, slow clouds 3 to 5 s, sunset 3 to 10 s, stars 20 to 30 s. At 25 fps, every second of movie takes 25 photos, so 10 seconds take 250. Use external power and turn off Auto Power Off on the camera.
        """
    static let movies = """
        Any series can become a movie on this Mac: a time-lapse from an interval series, a stop-motion movie from a burst, a focus pull from a focus bracket, or an exposure ramp from dark to bright from an exposure bracket.

        Every photo is one frame. The movie is saved next to the photos, as HEVC or ProRes. The app checks the free space first.

        These movies are made from photos. They are no clips of the camera and no recordings on this Mac.
        """
}
