import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// Where a photo comes from.
enum PhotoInput: Sendable {
    /// The example photo bundled with the app.
    case example
    /// A file from the photo library: HEIC, JPEG or a RAW/ProRAW DNG.
    case file(Data)
    /// A capture from the app's camera: the iPhone's processed photo and, when available, ProRAW.
    case capture(processed: Data, raw: Data?)
}

/// The photo's light with the iPhone's processing taken off as far as the file allows, for film
/// presets: a neutral develop of the raw data, or the processed photo expanded with its HDR gain map.
struct DevelopedPhoto: @unchecked Sendable {
    enum Source: Sendable {
        /// RAW or ProRAW: no tone curve, local tone mapping or sharpening.
        case raw
        /// A processed photo with an HDR gain map: highlights keep their real brightness.
        case hdr
        /// A processed photo without HDR data.
        case sdr
    }

    /// Linear light in extended sRGB primaries, exposure matched to the iPhone's version. Not yet
    /// scaled to the processed photo's pixel size.
    let image: CIImage
    let source: Source
    /// Small copy for the preset previews.
    let thumbnail: LinearThumbnail

    var tone: FilmTone { source == .raw ? .raw : .processed }
    /// Photos without HDR data get the renderer's highlight guess; the others carry real light.
    var highlightGain: Float { source == .sdr ? LensRenderer.highlightGain : 0 }
}

struct LensPhoto: Sendable {
    let id = UUID()
    let image: CGImage
    let focalLength35mm: Double?
    let aperture: Double?
    let developed: DevelopedPhoto?

    // Use the field of view of a Pro iPhone main camera when EXIF is missing.
    var captureFocalLength: Double { focalLength35mm ?? 24 }
}

actor ImageDecoder {
    private let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private lazy var context = CIContext(options: [
        .workingColorSpace: linearSpace,
        .workingFormat: CIFormat.RGBAh,
        .cacheIntermediates: false
    ])

    func load(_ input: PhotoInput) throws -> LensPhoto {
        try Task.checkCancellation()
        let source: CGImageSource?
        var rawData: Data?
        var processedData: Data?
        var exampleURL: URL?
        switch input {
        case .example:
            guard let url = Bundle.main.url(forResource: "Example", withExtension: "jpg") else { throw DecodeError.missingExample }
            source = CGImageSourceCreateWithURL(url as CFURL, nil)
            exampleURL = url
        case let .file(data):
            source = CGImageSourceCreateWithData(data as CFData, nil)
            if let source, Self.isRAW(source) { rawData = data } else { processedData = data }
        case let .capture(processed, raw):
            source = CGImageSourceCreateWithData(processed as CFData, nil)
            processedData = processed
            rawData = raw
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
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        try Task.checkCancellation()

        var developed: CIImage?
        var kind = DevelopedPhoto.Source.sdr
        if let rawData, var raw = Self.developRAW(rawData) {
            // The raw decoder turns the picture upright itself; if it ever hands back the sensor's
            // orientation instead, turn it so it lines up with the processed photo.
            let wide = raw.extent.width > raw.extent.height + 1, tall = raw.extent.height > raw.extent.width + 1
            if (wide && image.height > image.width) || (tall && image.width > image.height) {
                raw = raw.oriented(orientation)
            }
            developed = raw
            kind = .raw
        } else {
            let options: [CIImageOption: Any] = [.applyOrientationProperty: true, .expandToHDR: true]
            let processed = processedData.flatMap { CIImage(data: $0, options: options) }
                ?? exampleURL.flatMap { CIImage(contentsOf: $0, options: options) }
            if let processed {
                developed = processed
                kind = processed.contentHeadroom > 1.05 ? .hdr : .sdr
            }
        }
        return LensPhoto(
            image: image,
            focalLength35mm: Self.positiveNumber(exif?[kCGImagePropertyExifFocalLenIn35mmFilm]),
            aperture: Self.positiveNumber(exif?[kCGImagePropertyExifFNumber]),
            developed: developed.flatMap { self.finish($0, source: kind, matching: image) }
        )
    }

    // MARK: - Developing

    private static func isRAW(_ source: CGImageSource) -> Bool {
        guard let type = CGImageSourceGetType(source) as String?, let uti = UTType(type) else { return false }
        return uti.conforms(to: .rawImage)
    }

    /// Develops raw light neutrally: no tone curve, no local tone mapping, no sharpening, and
    /// highlights kept above white.
    private static func developRAW(_ data: Data) -> CIImage? {
        guard let filter = CIRAWFilter(imageData: data, identifierHint: nil) else { return nil }
        filter.boostAmount = 0
        if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
        if filter.isSharpnessSupported { filter.sharpnessAmount = 0 }
        filter.extendedDynamicRangeAmount = 2
        filter.isGamutMappingEnabled = false
        return filter.outputImage
    }

    /// Matches the developed photo's overall brightness to the iPhone's version and makes the
    /// preset preview thumbnail.
    private func finish(_ image: CIImage, source: DevelopedPhoto.Source, matching processed: CGImage) -> DevelopedPhoto? {
        let extent = image.extent
        guard extent.width >= 2, extent.height >= 2, extent.width.isFinite, extent.height.isFinite else { return nil }
        let long = 240.0
        let scale = min(1, long / max(extent.width, extent.height))
        let width = max(2, Int((extent.width * scale).rounded())), height = max(2, Int((extent.height * scale).rounded()))
        let small = image
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        var floats = [Float](repeating: 0, count: width * height * 4)
        floats.withUnsafeMutableBytes { buffer in
            context.render(small, toBitmap: buffer.baseAddress!, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: linearSpace)
        }
        var pixels = [SIMD3<Float>](repeating: .zero, count: width * height)
        for i in 0..<(width * height) {
            pixels[i] = SIMD3(floats[i * 4], floats[i * 4 + 1], floats[i * 4 + 2])
        }

        // Keep middle grey where the iPhone put the photo's typical brightness, so a preset
        // changes the photo's character rather than its exposure.
        let tone: FilmTone = source == .raw ? .raw : .processed
        var gain: Float = 1
        if let iPhoneMedian = Self.medianLuminance(of: processed) {
            let developedMedian = Self.median(pixels.map { simd_dot($0, SIMD3(0.2126, 0.7152, 0.0722)) })
            if developedMedian > 1e-5, iPhoneMedian > 1e-5 {
                let slope = Float(iPhoneMedian < 0.18 ? tone.contrastShadows : tone.contrastHighlights)
                let target = 0.18 * pow(iPhoneMedian / 0.18, 1 / slope)
                gain = min(max(target / developedMedian, 0.25), 8)
            }
        }
        var developed = image
        if abs(log2(gain)) > 0.03 {
            developed = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: log2(gain)])
            pixels = pixels.map { $0 * gain }
        }
        return DevelopedPhoto(image: developed, source: source,
                              thumbnail: LinearThumbnail(width: width, height: height, pixels: pixels))
    }

    private static func medianLuminance(of image: CGImage) -> Float? {
        let long = 160.0
        let scale = min(1, long / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        func linear(_ byte: UInt8) -> Float {
            let v = Float(byte) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        var values = [Float](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            values[i] = 0.2126 * linear(bytes[i * 4]) + 0.7152 * linear(bytes[i * 4 + 1]) + 0.0722 * linear(bytes[i * 4 + 2])
        }
        return median(values)
    }

    private static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.filter(\.isFinite).sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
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
