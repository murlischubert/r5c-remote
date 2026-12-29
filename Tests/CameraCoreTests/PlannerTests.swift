import CameraCore
import Testing

@Test func timeLapsesFitTheirEvent() {
    var plan = TimeLapsePlan(eventMinutes: 30, movieSeconds: 10, framesPerSecond: 25)
    #expect(plan.photos == 250 && plan.interval == 7.2 && plan.speedUp == 180)
    // The series never takes longer than the event.
    for minutes in [1.0, 7, 45, 90, 600] {
        for seconds in [4.0, 10, 33] {
            plan = TimeLapsePlan(eventMinutes: minutes, movieSeconds: seconds, framesPerSecond: 24)
            #expect(plan.interval * Double(plan.photos - 1) <= minutes * 60 + 1e-6 || plan.interval == 0.1, "\(minutes) \(seconds)")
        }
    }
    #expect(TimeLapsePlan(eventMinutes: 0, movieSeconds: 0).photos == 2 && TimeLapsePlan(eventMinutes: 0, movieSeconds: 0).interval == 0.1)
    #expect(TimeLapsePlan(eventMinutes: -5, movieSeconds: .infinity).photos == 90000)
    plan = TimeLapsePlan(eventMinutes: 30)
    #expect(plan.isPossible(exposure: 3.6) && !plan.isPossible(exposure: 7))
}

@Test func starsStayPoints() throws {
    // 14 mm at f/2.8: (35 · 2.8 + 30 · 4.39) / 14 = 16.4 s
    #expect(abs(try #require(StarRule.seconds(focalLength: 14, aperture: 2.8)) - 16.42) < 0.05)
    #expect(StarRule.speed(focalLength: 14, aperture: 2.8, choices: ["30", "20", "15", "13", "Bulb"]) == "15")
    #expect(StarRule.speed(focalLength: 800, aperture: 2.8, choices: ["30", "1/2"]) == nil && StarRule.seconds(focalLength: 0, aperture: 2.8) == nil)
    for (name, length) in [("RF24-70mm F2.8 L IS USM", 24.0), ("RF50mm F1.2 L USM", 50), ("EF 8-15mm f/4L", 8), ("RF-S7.8mm F4 STM DUAL", 7.8)] { #expect(StarRule.focalLength(of: name) == length, "\(name)") }
    #expect(StarRule.focalLength(of: "Unknown") == nil)
}

@Test func stacksCoverTheSubject() throws {
    // 1:1 at f/8: 2 · 8 · 0.00879 · 2 / 1 = 0.28 mm
    let plan = MacroPlan(magnification: 1, depth: 10)
    #expect(abs(try #require(plan.depthOfField(aperture: 8)) - 0.281) < 0.002)
    #expect(plan.photos(aperture: 8) == 55 && plan.effectiveAperture(8) == 16)
    #expect(MacroPlan(magnification: 0.1, depth: 5).photos(aperture: 11) == 2 && MacroPlan(magnification: 5, depth: 1000).photos(aperture: 2.8) == 500)
    #expect(MacroPlan(magnification: 0, depth: 5).photos(aperture: 8) == nil)
}

@Test func theRampChangesOneStepAtATime() throws {
    let speeds = ["1/250", "1/200", "1/160", "1/125", "1/100", "1/80", "1/60", "1/50", "1/40", "1/30", "1/25", "1/20", "1/15", "1/13", "1/10", "1/8", "1/6", "1/5", "1/4", "0.3", "0.4", "0.5", "0.6", "0.8", "1", "1.3", "1.6", "2", "2.5", "3.2", "4", "5", "6"]
    let sensitivities = ["100", "125", "160", "200", "250", "320", "400", "500", "640", "800", "1000", "1250", "1600", "2000", "2500", "3200", "4000"]
    var ramp = ExposureRamp(longest: 4), speed = "1/250", iso = "100", largest = 0.0, darkest = 0.0
    // Ten stops darker, and back again.
    for index in 0..<400 {
        let light = -10 * (1 - abs(Double(index) - 200) / 200)
        let taken = ExposureRamp.stops(seconds: try #require(ShutterSpeed.seconds(speed)), iso: try #require(Double(iso)))
        let settings = [CameraSetting(key: .shutterSpeed, label: "", group: "", value: speed, choices: speeds), CameraSetting(key: .iso, label: "", group: "", value: iso, choices: sensitivities)]
        let brightness = light + taken + (index == 60 ? 3 : 0)
        if index != 60 { darkest = min(darkest, brightness - ExposureRamp.stops(seconds: 1.0 / 250, iso: 100)) }
        guard let change = ramp.next(brightness: brightness, taken: taken, settings: settings) else { continue }
        // The aperture is never touched, and one photo with something bright in it does nothing.
        #expect(index != 60)
        if change.key == .shutterSpeed { speed = change.value } else { iso = change.value }
        largest = max(largest, abs(ExposureRamp.stops(seconds: try #require(ShutterSpeed.seconds(speed)), iso: try #require(Double(iso))) - taken))
    }
    #expect(largest < 0.45 && darkest > -2.3 && darkest < -0.5, "\(largest) \(darkest)")
    // The way back ends where it began: first the noise is gone, then the shutter gets shorter.
    #expect(iso == "100" && (ShutterSpeed.seconds(speed) ?? 1) < 1.0 / 125)
}

@Test func theRampEndsAtItsLimits() {
    var ramp = ExposureRamp(longest: 2, highestISO: 800)
    let settings = [CameraSetting(key: .shutterSpeed, label: "", group: "", value: "2", choices: ["1", "2", "4"]), CameraSetting(key: .iso, label: "", group: "", value: "800", choices: ["400", "800", "1600"])]
    for index in 0..<8 { #expect(ramp.next(brightness: -Double(index), taken: 4, settings: settings) == nil) }
    let automatic = [CameraSetting(key: .shutterSpeed, label: "", group: "", value: "2", choices: ["1", "2", "4"]), CameraSetting(key: .iso, label: "", group: "", value: "Auto", choices: ["Auto", "800"])]
    #expect(ramp.next(brightness: -9, taken: 4, settings: automatic) == nil && ramp.next(brightness: .nan, taken: 4, settings: settings) == nil)
}

@Test func theHistogramTellsAboutTheExposure() throws {
    func reading(_ filled: [Int: UInt32]) -> ExposureReading? {
        var histogram = [UInt32](repeating: 0, count: 256)
        for (level, count) in filled { histogram[level] = count }
        return ExposureReading(histogram: histogram, curve: .rec709)
    }
    #expect(reading([:]) == nil)
    #expect(try #require(reading([100: 900, 255: 100])).thirds == -6 && #require(reading([100: 990, 255: 10])).thirds == -3)
    // One lamp in a thousand pixels may clip.
    let fine = try #require(reading([200: 999, 255: 1]))
    #expect(fine.thirds == nil && fine.headroom > 0.3 && fine.headroom < 1.1)
    #expect(try #require(reading([60: 1000])).thirds.map { $0 >= 7 } == true)
}

@Test func lightIsEvenedOutButASunsetStays() {
    // Steps of a third of a stop on a slow change.
    let sunset: [Double] = (0..<120).map { index in
        let step = Double(index % 8) * -0.04
        return step - Double(index) / 30
    }
    let gains = PhotoBrightness.evening(sunset), result: [Double] = sunset.indices.map { sunset[$0] + gains[$0] }
    // How far a step from one photo to the next is away from the usual one.
    func roughness(_ values: [Double]) -> Double {
        let steps = zip(values, values.dropFirst()).map { $0.0 - $0.1 }, usual = steps.reduce(0, +) / Double(steps.count)
        return steps.map { abs($0 - usual) }.max() ?? 0
    }
    #expect(roughness(Array(result[12..<108])) < roughness(Array(sunset[12..<108])) / 3)
    #expect(abs(result[0] - sunset[0]) < 0.001 && abs(result[119] - sunset[119]) < 0.001 && abs(result[60] - sunset[60]) < 0.4)
    #expect(PhotoBrightness.evening([1, nil, 1]) == [0, 0, 0] && PhotoBrightness.evening([]).isEmpty && PhotoBrightness.evening([0, 9, 0]).allSatisfy { abs($0) <= 1 })
}
