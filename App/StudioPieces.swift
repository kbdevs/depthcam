import CoreGraphics
import SwiftUI

// Camera-style pieces the iPhone and Mac apps share: colours, f-number text, the focus box, the
// depth scan and the chips on the photo.

/// Camera-style colours used across the app.
enum Studio {
    /// Viewfinder yellow, as on a camera's focus box and settings.
    static let accent = Color(red: 1.0, green: 0.8, blue: 0.12)
    static let surface = Color.white.opacity(0.1)
    static let hairline = Color.white.opacity(0.14)
}

/// f-number text: "f/1.2", "f/0.95", "f/16".
enum FNumber {
    static func text(_ value: Double, prefix: Bool = true) -> String {
        let number: String
        if abs(value.rounded() - value) < 0.001 {
            number = String(format: "%.0f", value)
        } else if value < 1 {
            number = String(format: "%.2f", value)
        } else {
            number = String(format: "%.1f", value)
        }
        return prefix ? "f/" + number : number
    }
}

enum ApertureMarks {
    static func isFullStop(_ stop: Double) -> Bool {
        [1.0, 1.4, 2, 2.8, 4, 5.6, 8, 11, 16, 22].contains { abs($0 - stop) < 0.001 }
    }
}

/// An image of part of the photo (`source`, normalised) placed where that part falls in a view
/// that shows `target`. Lets a render for one zoom stand in, scaled, for the next.
struct PlacedImage: View {
    let image: CGImage
    let source: CGRect
    let target: CGRect

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = max(target.width, 1e-9), height = max(target.height, 1e-9)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width * source.width / width, height: size.height * source.height / height)
                .offset(x: (source.minX - target.minX) / width * size.width,
                        y: (source.minY - target.minY) / height * size.height)
        }
        .allowsHitTesting(false)
    }
}

/// The zoom, like a camera's zoom button: tap to see the whole photo again.
struct ZoomChip: View {
    let zoom: Double
    let accent: Color
    let reset: () -> Void

    var body: some View {
        let text = zoom.formatted(.number.precision(.fractionLength(1)))
        Button(action: reset) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 10, weight: .bold))
                Text(text + "×")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.black.opacity(0.62), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Zoomed in \(text) times. The saved photo is cropped to this view.")
        .accessibilityHint("Shows the whole photo again.")
    }
}

/// Marks a favourite card.
struct FavoriteStar: View {
    var body: some View {
        Image(systemName: "star.fill")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.tint)
            .padding(4)
            .background(.black.opacity(0.65), in: Circle())
            .offset(x: 5, y: -5)
            .transition(.scale.combined(with: .opacity))
            .accessibilityHidden(true)
    }
}

/// The focus box, as drawn by a camera's autofocus.
struct FocusReticle: View {
    let color: Color

    var body: some View {
        ZStack {
            Rectangle()
                .strokeBorder(color, lineWidth: 1.5)
            ForEach(0..<4, id: \.self) { side in
                Rectangle()
                    .fill(color)
                    .frame(width: 1.5, height: 6)
                    .offset(y: -24.5)
                    .rotationEffect(.degrees(Double(side) * 90))
            }
        }
        .frame(width: 58, height: 58)
        .shadow(color: .black.opacity(0.45), radius: 2)
        .accessibilityHidden(true)
    }
}

/// A scan line that sweeps the photo while the depth map is worked out.
struct DepthScan: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            color.opacity(0.08)
        } else {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let phase = CGFloat(t.truncatingRemainder(dividingBy: 1.8) / 1.8)
                GeometryReader { proxy in
                    let band = max(60, proxy.size.height * 0.22)
                    LinearGradient(colors: [color.opacity(0), color.opacity(0.26), color.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: band)
                        .overlay {
                            Rectangle()
                                .fill(color.opacity(0.75))
                                .frame(height: 1)
                        }
                        .offset(y: phase * (proxy.size.height + band) - band)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// A brief dark blink over the photo when saving, like a shutter closing.
struct ShutterFlash: View {
    let trigger: Int

    var body: some View {
        Color.black
            .keyframeAnimator(initialValue: 0.0, trigger: trigger) { content, opacity in
                content.opacity(opacity)
            } keyframes: { _ in
                CubicKeyframe(0.8, duration: 0.06)
                CubicKeyframe(0.0, duration: 0.24)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct CanvasChip: View {
    let text: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.black.opacity(0.62), in: Capsule())
    }
}

struct WorkingChip: View {
    let text: String?

    var body: some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            if let text {
                Text(text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, text == nil ? 7 : 10)
        .padding(.vertical, 7)
        .background(.black.opacity(0.55), in: Capsule())
    }
}
