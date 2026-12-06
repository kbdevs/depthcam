import CoreGraphics
import CoreML
import Foundation

struct DepthMap: Sendable {
    let width: Int
    let height: Int
    let inverseDepth: [Float]
    let predictionMilliseconds: Double
    /// Width of the model input the map came from; the metric scale depends on it.
    var modelWidth: Int?

    func inverseDepth(at point: CGPoint) -> Float {
        let x = min(max(point.x * CGFloat(width) - 0.5, 0), CGFloat(width - 1))
        let y = min(max(point.y * CGFloat(height) - 0.5, 0), CGFloat(height - 1))
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = Float(x - CGFloat(x0))
        let fy = Float(y - CGFloat(y0))
        let topLeft = inverseDepth[y0 * width + x0]
        let bottomLeft = inverseDepth[y1 * width + x0]
        let top = topLeft + fx * (inverseDepth[y0 * width + x1] - topLeft)
        let bottom = bottomLeft + fx * (inverseDepth[y1 * width + x1] - bottomLeft)
        return top + fy * (bottom - top)
    }

    func previewImage() -> CGImage? {
        let sample = stride(from: 0, to: inverseDepth.count, by: 16).map { inverseDepth[$0] }.sorted()
        guard !sample.isEmpty else { return nil }
        let low = sample[sample.count / 20]
        let high = sample[sample.count - 1 - sample.count / 20]
        let span = max(high - low, 0.00001)
        let pixels = inverseDepth.map { value in
            UInt8((255 * min(max((value - low) / span, 0), 1)).rounded())
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

actor DepthEstimator {
    private let modelURL: URL?
    private var currentModel: (name: String, model: MLModel)?

    init(modelURL: URL? = Bundle.main.url(forResource: "DepthPro2", withExtension: "mlmodelc")) {
        self.modelURL = modelURL
    }

    /// Model input sizes to try, largest first. Depth Pro 2 resolves finer edges at larger sizes,
    /// and 1536 x 1152 is about the resolution the blur is rendered at. 512 x 384 needs far less
    /// memory and is the fallback.
    static func inputSizes(for image: CGImage) -> [(width: Int, height: Int)] {
        image.width >= image.height ? [(1536, 1152), (512, 384)] : [(1152, 1536), (384, 512)]
    }

    static func inputSize(for image: CGImage) -> (width: Int, height: Int) {
        inputSizes(for: image)[0]
    }

    func estimate(_ image: CGImage) throws -> DepthMap {
        var failure: Error?
        for size in Self.inputSizes(for: image) {
            do {
                return try estimate(image, width: size.width, height: size.height)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
                currentModel = nil
            }
        }
        throw failure ?? DepthError.invalidOutput
    }

    private func estimate(_ image: CGImage, width: Int, height: Int) throws -> DepthMap {
        try Task.checkCancellation()
        let model = try loadModel(named: "res_\(width)x\(height)")
        let (frame, content) = try Self.prepare(image, width: width, height: height)
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "frame": MLFeatureValue(multiArray: frame)
        ])

        try Task.checkCancellation()
        let start = ContinuousClock.now
        let prediction = try model.prediction(from: input)
        let duration = start.duration(to: .now).components
        try Task.checkCancellation()

        guard let output = prediction.featureValue(for: "inverse_depth")?.multiArrayValue,
              output.dataType == .float32,
              output.shape.map(\.intValue) == [1, height, width] else {
            throw DepthError.invalidOutput
        }
        let strides = output.strides.map(\.intValue)
        var values = [Float]()
        values.reserveCapacity(content.width * content.height)
        try output.withUnsafeBufferPointer(ofType: Float.self) { pixels in
            for y in content.y..<(content.y + content.height) {
                for x in content.x..<(content.x + content.width) {
                    let value = pixels[y * strides[1] + x * strides[2]]
                    guard value.isFinite else { throw DepthError.invalidOutput }
                    values.append(max(0, value))
                }
            }
        }

        return DepthMap(
            width: content.width,
            height: content.height,
            inverseDepth: values,
            predictionMilliseconds: Double(duration.seconds) * 1_000
                + Double(duration.attoseconds) / 1e15,
            modelWidth: width
        )
    }

    private func loadModel(named name: String) throws -> MLModel {
        if let currentModel, name == currentModel.name { return currentModel.model }
        guard let modelURL else { throw DepthError.missingModel }
        // Release the previous orientation before Core ML prepares another graph.
        currentModel = nil
        let configuration = MLModelConfiguration()
        configuration.functionName = name
        #if targetEnvironment(simulator)
        // The simulator GPU backend cannot load this multi-function package.
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .cpuAndGPU
        #endif
        let model: MLModel
        do {
            model = try MLModel(contentsOf: modelURL, configuration: configuration)
        } catch {
            guard configuration.computeUnits != .cpuOnly else { throw error }
            configuration.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: modelURL, configuration: configuration)
        }
        currentModel = (name, model)
        return model
    }

    private typealias Content = (x: Int, y: Int, width: Int, height: Int)

    private static func prepare(
        _ image: CGImage, width: Int, height: Int
    ) throws -> (MLMultiArray, Content) {
        let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let contentWidth = max(1, Int((Double(image.width) * scale).rounded()))
        let contentHeight = max(1, Int((Double(image.height) * scale).rounded()))
        let content = (
            x: (width - contentWidth) / 2, y: (height - contentHeight) / 2,
            width: contentWidth, height: contentHeight
        )

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(
                data: nil, width: content.width, height: content.height, bitsPerComponent: 8,
                bytesPerRow: content.width * 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                    | CGImageAlphaInfo.noneSkipLast.rawValue
              ),
              let data = bitmap.data else { throw DepthError.prepareImage }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: content.width, height: content.height))
        let rgba = data.assumingMemoryBound(to: UInt8.self)

        let frame = try MLMultiArray(
            shape: [1, 3, NSNumber(value: height), NSNumber(value: width)], dataType: .float32
        )
        // Extend the edges to fill the model input. Crop the depth map to the same area.
        frame.withUnsafeMutableBufferPointer(ofType: Float.self) { pixels, strides in
            for y in 0..<height {
                let sourceY = min(max(0, y - content.y), content.height - 1)
                for x in 0..<width {
                    let sourceX = min(max(0, x - content.x), content.width - 1)
                    let source = sourceY * bitmap.bytesPerRow + sourceX * 4
                    let target = y * strides[2] + x * strides[3]
                    pixels[target] = Float(rgba[source]) / 255
                    pixels[target + strides[1]] = Float(rgba[source + 1]) / 255
                    pixels[target + 2 * strides[1]] = Float(rgba[source + 2]) / 255
                }
            }
        }
        return (frame, content)
    }

    private enum DepthError: LocalizedError {
        case missingModel, prepareImage, invalidOutput

        var errorDescription: String? {
            switch self {
            case .missingModel: "The Depth Pro 2 model is missing from this build."
            case .prepareImage: "The app could not prepare this photo for depth estimation."
            case .invalidOutput: "Depth Pro 2 returned an invalid depth map."
            }
        }
    }
}
