import CoreGraphics
import Foundation
import ImageIO

struct LensPhoto: Sendable {
    let id = UUID()
    let image: CGImage
    let focalLength35mm: Double?
    let aperture: Double?

    // Use the field of view of a Pro iPhone main camera when EXIF is missing.
    var captureFocalLength: Double { focalLength35mm ?? 24 }
}

actor ImageDecoder {
    func load(_ data: Data?) throws -> LensPhoto {
        try Task.checkCancellation()
        let source: CGImageSource?
        if let data {
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else if let sample = Bundle.main.url(forResource: "Example", withExtension: "jpg") {
            source = CGImageSourceCreateWithURL(sample as CFURL, nil)
        } else {
            throw DecodeError.missingExample
        }

        // Bound memory for large photos and apply the EXIF orientation during decoding.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Full resolution, so lenses that crop to a narrower field keep their detail.
            kCGImageSourceThumbnailMaxPixelSize: 8192,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else { throw DecodeError.invalidImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        return LensPhoto(
            image: image,
            focalLength35mm: Self.positiveNumber(exif?[kCGImagePropertyExifFocalLenIn35mmFilm]),
            aperture: Self.positiveNumber(exif?[kCGImagePropertyExifFNumber])
        )
    }

    private static func positiveNumber(_ property: Any?) -> Double? {
        guard let number = (property as? NSNumber)?.doubleValue,
              number.isFinite, number > 0 else { return nil }
        return number
    }

    private enum DecodeError: LocalizedError {
        case invalidImage, missingExample

        var errorDescription: String? {
            switch self {
            case .invalidImage: "Depth Lens could not open this photo."
            case .missingExample: "The example photo is missing from this build."
            }
        }
    }
}
