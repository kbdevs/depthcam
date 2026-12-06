import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PhotoCamera: UIViewControllerRepresentable {
    let onResult: (Result<Data?, Error>) -> Void

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let onResult: (Result<Data?, Error>) -> Void

        init(onResult: @escaping (Result<Data?, Error>) -> Void) {
            self.onResult = onResult
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onResult(.success(nil))
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let data = NSMutableData()
            guard let photo = info[.originalImage] as? UIImage, let image = photo.cgImage,
                  let destination = CGImageDestinationCreateWithData(
                    data, UTType.jpeg.identifier as CFString, 1, nil
                  ) else {
                onResult(.failure(CocoaError(.fileWriteUnknown)))
                return
            }

            var metadata = info[.mediaMetadata] as? [String: Any] ?? [:]
            metadata[kCGImagePropertyOrientation as String] = Self.orientation(photo.imageOrientation).rawValue
            metadata[kCGImageDestinationLossyCompressionQuality as String] = 0.98
            CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                onResult(.failure(CocoaError(.fileWriteUnknown)))
                return
            }
            onResult(.success(data as Data))
        }

        private static func orientation(_ value: UIImage.Orientation) -> CGImagePropertyOrientation {
            switch value {
            case .up: .up
            case .down: .down
            case .left: .left
            case .right: .right
            case .upMirrored: .upMirrored
            case .downMirrored: .downMirrored
            case .leftMirrored: .leftMirrored
            case .rightMirrored: .rightMirrored
            @unknown default: .up
            }
        }
    }
}
