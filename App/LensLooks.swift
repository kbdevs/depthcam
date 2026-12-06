import Foundation

/// A named look for people who don't know lenses: a plain-language name for one real lens and setting.
struct LensLook: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let summary: String
    let lensID: String
    var control = 0.0

    var lens: LensSpec? { LensCatalog.lens(id: lensID) }
    /// Sample image bundled with the app, rendered through this look.
    var thumbnailName: String { "look-\(id).jpg" }
}

enum LensLooks {
    static let all: [LensLook] = [
        LensLook(id: "portrait", name: "Portrait",
                 summary: "Made for people. A smooth, creamy background that makes faces stand out.",
                 lensID: "canon-rf-85-f1.2l"),
        LensLook(id: "natural", name: "Natural",
                 summary: "An everyday classic. Softly blurred background, true to life.",
                 lensID: "zeiss-planar-50-f1.4"),
        LensLook(id: "dreamy", name: "Dreamy",
                 summary: "Soft and glowing, with loads of blur.",
                 lensID: "canon-50-f0.95"),
        LensLook(id: "swirl", name: "Swirl",
                 summary: "A vintage lens that makes the background swirl around your subject.",
                 lensID: "helios-44-2-58-f2"),
        LensLook(id: "night", name: "Night lights",
                 summary: "Turns lights into big, round, glowing balls. Best after dark.",
                 lensID: "nikon-z-58-f0.95-noct"),
        LensLook(id: "silky", name: "Silky",
                 summary: "The smoothest blur there is, with no hard edges.",
                 lensID: "minolta-stf-135-f2.8"),
        LensLook(id: "glow", name: "Soft glow",
                 summary: "A hazy, romantic glow over the whole picture.",
                 lensID: "canon-ef-135-f2.8-soft", control: 0.6),
        LensLook(id: "movie", name: "Movie",
                 summary: "A classic film-set lens with painterly blur.",
                 lensID: "cooke-speed-panchro-75-f2"),
        LensLook(id: "vintage", name: "Vintage",
                 summary: "Gentle glow and darker corners, like a 1950s camera.",
                 lensID: "zeiss-sonnar-50-f1.5"),
        LensLook(id: "melt", name: "Melt",
                 summary: "A long lens that melts the background away completely.",
                 lensID: "canon-ef-200-f1.8l"),
    ].filter { $0.lens != nil }

    static var standard: LensLook? { all.first }

    /// The look that uses this lens at its neutral setting, if there is one.
    static func look(for lens: LensSpec, control: Double) -> LensLook? {
        all.first { $0.lensID == lens.id && abs($0.control - control) < 0.001 }
    }
}

extension LensSpec {
    /// The narrowest stop the blur control reaches.
    private var closedAperture: Double { min(minAperture ?? 16, 16) }

    /// The stop for a blur amount from 0 (least blur) to 1 (wide open, most blur),
    /// spaced evenly in stops and snapped to the lens's third stops.
    func aperture(forBlur blur: Double) -> Double {
        let open = maxAperture, closed = closedAperture
        guard closed > open * 1.04 else { return open }
        let target = open * pow(closed / open, 1 - min(max(blur, 0), 1))
        return apertures.min { abs(log($0 / target)) < abs(log($1 / target)) } ?? open
    }

    /// The stops on the blur dial, from the narrowest it reaches (least blur) to wide open.
    var blurStops: [Double] {
        let open = maxAperture, closed = closedAperture
        guard closed > open * 1.04 else { return [open] }
        return apertures.filter { $0 <= closed * 1.001 }.sorted(by: >)
    }

    func blur(forAperture aperture: Double) -> Double {
        let open = maxAperture, closed = closedAperture
        guard closed > open * 1.04 else { return 1 }
        return min(max(1 - log(aperture / open) / log(closed / open), 0), 1)
    }
}
