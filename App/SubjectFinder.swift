import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Picks a starting focus point on the photo's main subject, so the effect looks right before the user taps.
enum SubjectFinder {
    /// A point on the main subject in normalised photo coordinates (origin top left).
    static func focusPoint(for image: CGImage, depthMap: DepthMap) -> CGPoint {
        let small = downscaled(image, maxSide: 1024) ?? image
        if let point = foregroundPoint(in: small) { return point }
        if let point = salientPoint(in: small, depthMap: depthMap) { return point }
        return nearestPoint(in: depthMap)
    }

    /// Dioptre span between the nearest and farthest parts of the photo. Little span means little to blur.
    static func depthSpan(depthMap: DepthMap, metricScale: Double) -> Double {
        let range = LensRenderer.sceneVergence(depthMap: depthMap, region: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               metricScale: metricScale)
        return range.upperBound - range.lowerBound
    }

    /// The largest foreground instance (person, pet, object), as Photos uses to lift subjects.
    private static func foregroundPoint(in image: CGImage) -> CGPoint? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first,
              !observation.allInstances.isEmpty else { return nil }
        let mask = observation.instanceMask
        guard CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8 else { return nil }
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let rowBytes = CVPixelBufferGetBytesPerRow(mask)

        // Area of each instance, weighted toward the middle of the frame.
        var weight = [Double](repeating: 0, count: 256)
        var sumX = [Double](repeating: 0, count: 256), sumY = [Double](repeating: 0, count: 256)
        var count = [Double](repeating: 0, count: 256)
        for y in 0..<height {
            let ny = (Double(y) + 0.5) / Double(height)
            for x in 0..<width {
                let label = Int(base[y * rowBytes + x])
                guard label != 0 else { continue }
                let nx = (Double(x) + 0.5) / Double(width)
                let centrality = 1 - 0.6 * min(hypot(nx - 0.5, ny - 0.5) / 0.7, 1)
                weight[label] += centrality
                sumX[label] += Double(x)
                sumY[label] += Double(y)
                count[label] += 1
            }
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), count[best] > 0,
              count[best] > Double(width * height) * 0.002 else { return nil }
        // The centroid can fall outside a curved shape; use the instance pixel nearest to it.
        let cx = sumX[best] / count[best], cy = sumY[best] / count[best]
        var nearest: (x: Int, y: Int)?
        var nearestDistance = Double.infinity
        for y in 0..<height {
            for x in 0..<width where Int(base[y * rowBytes + x]) == best {
                let distance = (Double(x) - cx) * (Double(x) - cx) + (Double(y) - cy) * (Double(y) - cy)
                if distance < nearestDistance {
                    nearestDistance = distance
                    nearest = (x, y)
                }
            }
        }
        guard let nearest else { return nil }
        return CGPoint(x: (Double(nearest.x) + 0.5) / Double(width), y: (Double(nearest.y) + 0.5) / Double(height))
    }

    /// The most eye-catching region, and within it the nearest part.
    private static func salientPoint(in image: CGImage, depthMap: DepthMap) -> CGPoint? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil,
              let box = request.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence })?.boundingBox,
              box.width > 0.01, box.height > 0.01 else { return nil }
        // Vision boxes start at the bottom left.
        let region = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        return nearestPoint(in: depthMap, region: region)
    }

    /// The nearest sizeable part of a region, closest to its centre.
    private static func nearestPoint(in depthMap: DepthMap,
                                     region: CGRect = CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.7)) -> CGPoint {
        let steps = 20
        var samples: [(point: CGPoint, inverse: Float)] = []
        for row in 0..<steps {
            for column in 0..<steps {
                let point = CGPoint(x: region.minX + (Double(column) + 0.5) / Double(steps) * region.width,
                                    y: region.minY + (Double(row) + 0.5) / Double(steps) * region.height)
                samples.append((point, depthMap.inverseDepth(at: point)))
            }
        }
        let sorted = samples.map(\.inverse).sorted()
        let threshold = sorted[Int(Double(sorted.count - 1) * 0.8)]
        let centre = CGPoint(x: region.midX, y: region.midY)
        let near = samples.filter { $0.inverse >= threshold }
        return near.min { hypot($0.point.x - centre.x, $0.point.y - centre.y) < hypot($1.point.x - centre.x, $1.point.y - centre.y) }?
            .point ?? centre
    }

    private static func downscaled(_ image: CGImage, maxSide: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxSide else { return image }
        let scale = Double(maxSide) / Double(longest)
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
