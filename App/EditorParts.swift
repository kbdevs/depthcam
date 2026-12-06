import CoreHaptics
import SwiftUI
import UIKit

/// The editor layouts to try side by side, picked under Layout in the ⋯ menu.
enum EditorStyle: String, CaseIterable, Identifiable {
    case ring, rangefinder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ring: "Aperture ring"
        case .rangefinder: "Rangefinder"
        }
    }

    var systemImage: String {
        switch self {
        case .ring: "circle.dashed"
        case .rangefinder: "textformat"
        }
    }
}

/// Fades a row out at both ends, so it reads as continuing past the screen.
private struct EdgeFade: ViewModifier {
    var amount: CGFloat = 0.18

    func body(content: Content) -> some View {
        content.mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: amount),
                                   .init(color: .black, location: 1 - amount), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
    }
}

extension View {
    func edgeFade(_ amount: CGFloat = 0.18) -> some View {
        modifier(EdgeFade(amount: amount))
    }
}

/// Detent clicks for the ring and rulers, played through Core Haptics so each one is short and
/// crisp: a light click per step, a firmer one on a full stop, and a dull knock at either end.
@MainActor
final class DetentHaptics {
    static let shared = DetentHaptics()

    private var engine: CHHapticEngine?
    private var patterns: [Kind: CHHapticPattern] = [:]
    private let fallback = UIImpactFeedbackGenerator(style: .rigid)

    enum Kind { case step, majorStep, end }

    private init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        engine = try? CHHapticEngine()
        engine?.playsHapticsOnly = true
        engine?.isAutoShutdownEnabled = true
        patterns = [
            .step: Self.click(intensity: 0.5, sharpness: 0.82),
            .majorStep: Self.click(intensity: 0.9, sharpness: 0.95),
            .end: Self.click(intensity: 1, sharpness: 0.25),
        ].compactMapValues { $0 }
    }

    /// Starts the engine ahead of the first click, so it isn't late.
    func prepare() {
        try? engine?.start()
        fallback.prepare()
    }

    func play(_ kind: Kind) {
        if let engine, let pattern = patterns[kind] {
            do {
                try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // The engine may have stopped while the app was in the background.
                try? engine.start()
                if (try? engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)) != nil { return }
            }
        }
        switch kind {
        case .step: fallback.impactOccurred(intensity: 0.5)
        case .majorStep: fallback.impactOccurred(intensity: 0.9)
        case .end: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
    }

    private static func click(intensity: Float, sharpness: Float) -> CHHapticPattern? {
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: 0)
        return try? CHHapticPattern(events: [event], parameters: [])
    }
}

/// Drag state shared by the ruler and the ring: the scale follows the finger, steps snap with a
/// click, pushing past either end knocks once, and the scale settles on the chosen step.
private struct StepDrag {
    var origin: Double?
    var position: Double?
    var lastStep: Int?
    var pinned = false

    /// The step under the index for a drag, playing its click when it changes.
    @MainActor
    mutating func change(translation: Double, perStep: Double, selected: Int, count: Int, major: (Int) -> Bool) -> Int {
        if origin == nil {
            origin = Double(selected)
            lastStep = selected
            DetentHaptics.shared.prepare()
        }
        let unclamped = (origin ?? 0) - translation / perStep
        let top = Double(max(count - 1, 0))
        let raw = min(max(unclamped, 0), top)
        position = raw
        let step = Int(raw.rounded())
        if step != lastStep {
            lastStep = step
            DetentHaptics.shared.play(major(step) ? .majorStep : .step)
        }
        let pushing = unclamped < -0.35 || unclamped > top + 0.35
        if pushing && !pinned { DetentHaptics.shared.play(.end) }
        pinned = pushing
        return step
    }

    mutating func end() {
        origin = nil
        lastStep = nil
        pinned = false
    }
}

/// A camera-style ruler: steps slide under a fixed yellow index, labelled where `label` says.
/// Drag it, with a click at each step; the value is chosen live and committed on release.
struct StepRuler: View {
    let count: Int
    let selected: Int
    let label: (Int) -> String?
    var spacing: CGFloat = 14
    /// A new step, and whether the finger has lifted.
    let choose: (Int, Bool) -> Void

    @State private var drag = StepDrag()

    var body: some View {
        let index = drag.position ?? Double(selected)
        Canvas { context, size in
            let mid = size.width / 2
            let base = size.height - 2
            for i in 0..<count {
                let x = mid + CGFloat(Double(i) - index) * spacing
                guard x > -30, x < size.width + 30 else { continue }
                let text = label(i)
                let major = text != nil
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: base))
                tick.addLine(to: CGPoint(x: x, y: base - (major ? 12 : 7)))
                context.stroke(tick, with: .color(.white.opacity(major ? 0.8 : 0.3)), lineWidth: major ? 1.4 : 1)
                if let text {
                    let current = i == selected
                    context.draw(Text(text)
                                    .font(.system(size: 11, weight: current ? .semibold : .regular, design: .monospaced))
                                    .foregroundStyle(.white.opacity(current ? 0.95 : 0.5)),
                                 at: CGPoint(x: x, y: base - 23))
                }
            }
        }
        .edgeFade()
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(Studio.accent)
                .frame(width: 2.5, height: 17)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let step = drag.change(translation: value.translation.width, perStep: spacing, selected: selected,
                                       count: count, major: { label($0) != nil })
                if step != selected { choose(step, false) }
            }
            .onEnded { _ in
                let step = Int((drag.position ?? Double(selected)).rounded())
                drag.end()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { drag.position = nil }
                choose(step, true)
            })
        .accessibilityElement()
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if selected + 1 < count { choose(selected + 1, true) }
            case .decrement: if selected > 0 { choose(selected - 1, true) }
            @unknown default: break
            }
        }
    }
}

/// An aperture ring seen from above the lens. The ring runs off both sides and fades away
/// smoothly; its stops, grip ridges and numbers turn under a fixed index, with the look's name
/// and the value inside the curve. Drag sideways to turn it with a click at each stop, or flick
/// it and it spins on, slowing to a stop.
struct ApertureRing: View {
    let count: Int
    let selected: Int
    let label: (Int) -> String?
    /// Shown inside the curve: the look or film, and the setting.
    let title: String
    let value: String
    var degreesPerStep: Double = 4.5
    let choose: (Int, Bool) -> Void

    @State private var drag = StepDrag()
    @State private var spin: Task<Void, Never>?

    private let band = 34.0
    private let top = 14.0
    /// Where the ring has faded out completely, and where it starts to fade.
    private let fadeEnd = 56.0
    private let fadeStart = 30.0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = Double(size.width)
            let radius = width * 0.66
            let center = CGPoint(x: width / 2, y: top + band / 2 + radius)
            let pointsPerStep = radius * degreesPerStep * .pi / 180
            let turned = drag.position ?? Double(selected)
            ZStack {
                Canvas { context, _ in
                    drawRing(in: &context, center: center, radius: radius, turned: turned)
                }
                .mask {
                    // Fade the ring out along its length, so it dissolves rather than ends.
                    AngularGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: (fadeEnd - fadeStart) / (2 * fadeEnd)),
                        .init(color: .black, location: 1 - (fadeEnd - fadeStart) / (2 * fadeEnd)),
                        .init(color: .clear, location: 1),
                    ], center: UnitPoint(x: 0.5, y: center.y / max(size.height, 1)),
                    startAngle: .degrees(-90 - fadeEnd), endAngle: .degrees(-90 + fadeEnd))
                }
                .edgeFade(0.1)
                VStack(spacing: 1) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(value)
                        .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Studio.accent)
                        .contentTransition(.numericText())
                        .animation(.snappy(duration: 0.18), value: value)
                }
                .frame(width: max(width * 0.48, 120))
                .position(x: width / 2, y: top + band + 50)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    spin?.cancel()
                    let step = drag.change(translation: value.translation.width, perStep: pointsPerStep, selected: selected,
                                           count: count, major: { label($0) != nil })
                    if step != selected { choose(step, false) }
                }
                .onEnded { value in
                    let raw = drag.position ?? Double(selected)
                    drag.end()
                    // A flick keeps the ring turning; it slows to a stop like a greased ring.
                    let flick = -(value.predictedEndTranslation.width - value.translation.width) / pointsPerStep * 0.55
                    let target = Int(min(max((raw + flick).rounded(), 0), Double(count - 1)))
                    spinTo(target, from: Int(raw.rounded()))
                })
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if selected + 1 < count { choose(selected + 1, true) }
            case .decrement: if selected > 0 { choose(selected - 1, true) }
            @unknown default: break
            }
        }
    }

    private func spinTo(_ target: Int, from start: Int) {
        spin?.cancel()
        let steps = abs(target - start)
        guard steps > 1 else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { drag.position = nil }
            choose(target, true)
            return
        }
        let direction = target > start ? 1 : -1
        spin = Task { @MainActor in
            for k in 1...steps {
                let progress = Double(k) / Double(steps)
                try? await Task.sleep(for: .milliseconds(Int(16 + 74 * progress * progress)))
                if Task.isCancelled { return }
                let step = start + direction * k
                withAnimation(.linear(duration: 0.06)) { drag.position = Double(step) }
                DetentHaptics.shared.play(label(step) != nil ? .majorStep : .step)
                choose(step, k == steps)
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { drag.position = nil }
        }
    }

    private func drawRing(in context: inout GraphicsContext, center: CGPoint, radius: Double, turned: Double) {
        let inner = radius - band / 2, outer = radius + band / 2
        let sweep = Angle.degrees(fadeEnd + 4)
        // The ring's face: brighter on top, like light falling on a metal barrel.
        var arc = Path()
        arc.addArc(center: center, radius: radius, startAngle: .degrees(-90) - sweep, endAngle: .degrees(-90) + sweep, clockwise: false)
        context.stroke(arc, with: .linearGradient(Gradient(colors: [.white.opacity(0.13), .white.opacity(0.05)]),
                                                  startPoint: CGPoint(x: center.x, y: top),
                                                  endPoint: CGPoint(x: center.x, y: top + band * 2.4)),
                       lineWidth: band)
        for edge in [inner, outer] {
            var line = Path()
            line.addArc(center: center, radius: edge, startAngle: .degrees(-90) - sweep, endAngle: .degrees(-90) + sweep, clockwise: false)
            context.stroke(line, with: .color(.white.opacity(edge == outer ? 0.16 : 0.08)), lineWidth: 0.75)
        }
        func point(_ r: Double, _ degrees: Double) -> CGPoint {
            let radians = degrees * .pi / 180
            return CGPoint(x: center.x + r * sin(radians), y: center.y - r * cos(radians))
        }
        // Grip ridges along the inner edge, turning with the ring.
        let ridge = 2.25
        let offset = (turned * degreesPerStep).truncatingRemainder(dividingBy: ridge)
        var ridgeAngle = -fadeEnd - offset
        while ridgeAngle <= fadeEnd {
            var line = Path()
            line.move(to: point(inner + 2.5, ridgeAngle))
            line.addLine(to: point(inner + 8, ridgeAngle))
            context.stroke(line, with: .color(.white.opacity(0.07)), lineWidth: 1)
            ridgeAngle += ridge
        }
        // Stops and their numbers.
        for i in 0..<count {
            let degrees = (Double(i) - turned) * degreesPerStep
            guard abs(degrees) <= fadeEnd else { continue }
            let text = label(i)
            let major = text != nil
            var tick = Path()
            tick.move(to: point(outer - 2, degrees))
            tick.addLine(to: point(outer - (major ? 12 : 7), degrees))
            context.stroke(tick, with: .color(.white.opacity(major ? 0.9 : 0.38)), lineWidth: major ? 1.5 : 1)
            if let text {
                var labelContext = context
                let at = point(outer - 21, degrees)
                labelContext.translateBy(x: at.x, y: at.y)
                labelContext.rotate(by: .degrees(degrees))
                let current = i == selected
                labelContext.draw(Text(text)
                                    .font(.system(size: 11, weight: current ? .bold : .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(current ? 0.98 : 0.6)),
                                  at: .zero)
            }
        }
        // The fixed index: a yellow notch across the ring's edge and a pointer above it.
        var notch = Path()
        notch.move(to: point(outer + 1, 0))
        notch.addLine(to: point(outer - 9, 0))
        context.stroke(notch, with: .color(Studio.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        var pointer = Path()
        pointer.move(to: CGPoint(x: center.x - 5.5, y: top - 11))
        pointer.addLine(to: CGPoint(x: center.x + 5.5, y: top - 11))
        pointer.addLine(to: CGPoint(x: center.x, y: top - 3))
        pointer.closeSubpath()
        context.fill(pointer, with: .color(Studio.accent))
    }
}

/// One choice in a snapping row.
struct StripItem: Identifiable, Equatable {
    let id: String
    let title: String
    var favorite = false
    /// Opens something rather than being chosen, such as All lenses, shown with this symbol.
    var opensSymbol: String?

    var opens: Bool { opensSymbol != nil }
}

/// A row that turns like a dial: it follows the finger with a click at each item, a flick
/// carries on and slows to a stop item by item, and it always settles with one item exactly in
/// the middle, which is then chosen. Tap an item to bring it to the middle; touch and hold one
/// to favourite it.
struct SnapStrip<Content: View>: View {
    let items: [StripItem]
    let selected: String?
    let itemWidth: CGFloat
    let choose: (String) -> Void
    var hold: ((String) -> Void)?
    /// An item, and whether it's the one in the middle.
    @ViewBuilder let content: (StripItem, Bool) -> Content

    /// Where the row is, in items, while it's dragged or settling; nil when it rests on `selected`.
    @State private var position: Double?
    @State private var dragStart: Double?
    @State private var lastDetent: Int?
    @State private var spin: Task<Void, Never>?

    private var selectedIndex: Int { items.firstIndex { $0.id == selected } ?? 0 }
    private var lastIndex: Int { max(items.count - 1, 0) }

    var body: some View {
        GeometryReader { proxy in
            let current = position ?? Double(selectedIndex)
            let middle = Int(current.rounded())
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    content(item, index == middle)
                        .frame(width: itemWidth, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { tap(index) }
                        .onLongPressGesture(minimumDuration: 0.45) {
                            if !item.opens { hold?(item.id) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(item.favorite ? "\(item.title), favourite" : item.title)
                        .accessibilityAddTraits(item.id == selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { tap(index) }
                        .accessibilityAction(named: item.favorite ? "Remove from favourites" : "Add to favourites") {
                            if !item.opens { hold?(item.id) }
                        }
                }
            }
            .offset(x: proxy.size.width / 2 - itemWidth / 2 - CGFloat(current) * itemWidth)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .animation(position == nil ? .spring(response: 0.38, dampingFraction: 0.88) : nil, value: selectedIndex)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { value in
                    spin?.cancel()
                    if dragStart == nil {
                        dragStart = current
                        lastDetent = Int(current.rounded())
                        DetentHaptics.shared.prepare()
                    }
                    let raw = (dragStart ?? current) - Double(value.translation.width / itemWidth)
                    // Past either end the row resists, like a rubber band.
                    let top = Double(lastIndex)
                    let banded = raw < 0 ? raw / 3 : (raw > top ? top + (raw - top) / 3 : raw)
                    position = banded
                    let detent = Int(min(max(banded, 0), top).rounded())
                    if detent != lastDetent {
                        lastDetent = detent
                        DetentHaptics.shared.play(.step)
                    }
                }
                .onEnded { value in
                    let raw = position ?? current
                    dragStart = nil
                    let flick = -Double((value.predictedEndTranslation.width - value.translation.width) / itemWidth) * 0.7
                    let target = Int(min(max((raw + flick).rounded(), 0), Double(lastIndex)))
                    run(to: target, from: raw)
                })
        }
        .edgeFade(0.12)
    }

    private func tap(_ index: Int) {
        guard items.indices.contains(index) else { return }
        if items[index].opens {
            choose(items[index].id)
            return
        }
        if index != Int((position ?? Double(selectedIndex)).rounded()) { DetentHaptics.shared.play(.step) }
        run(to: index, from: position ?? Double(selectedIndex))
    }

    /// Turns the row to `target`, an item at a time for long throws, then settles and chooses it.
    private func run(to requested: Int, from raw: Double) {
        spin?.cancel()
        // Resting on All lenses doesn't choose it; stop at the item before.
        var target = requested
        while target > 0, items.indices.contains(target), items[target].opens { target -= 1 }
        let start = Int(min(max(raw, 0), Double(lastIndex)).rounded())
        let steps = abs(target - start)
        let direction = target >= start ? 1 : -1
        spin = Task { @MainActor in
            // A long throw coasts item by item, clicking as each passes the middle; a short one
            // already clicked under the finger.
            if steps > 1 {
                for k in 1..<steps {
                    let progress = Double(k) / Double(steps)
                    withAnimation(.linear(duration: 0.07)) { position = Double(start + direction * k) }
                    DetentHaptics.shared.play(.step)
                    try? await Task.sleep(for: .milliseconds(Int(22 + 80 * progress * progress)))
                    if Task.isCancelled { return }
                }
                DetentHaptics.shared.play(.step)
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { position = Double(target) }
            if items.indices.contains(target), items[target].id != selected { choose(items[target].id) }
            try? await Task.sleep(for: .milliseconds(420))
            if Task.isCancelled || dragStart != nil { return }
            // Rest on the choice; if it couldn't be chosen, the row goes back to what is.
            position = nil
        }
    }
}

/// Pictures in a snapping row: each look's sample, or the photo through each film.
struct ThumbStrip: View {
    let items: [StripItem]
    let selected: String?
    let image: (StripItem) -> Image?
    let choose: (String) -> Void
    var hold: ((String) -> Void)?

    var body: some View {
        SnapStrip(items: items, selected: selected, itemWidth: 62, choose: choose, hold: hold) { item, on in
            if let symbol = item.opensSymbol {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Studio.surface)
                    .frame(width: 48, height: 48)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .padding(3)
            } else {
                StripThumb(image: image(item), selected: on, favorite: item.favorite, side: 48)
                    .opacity(on ? 1 : 0.72)
            }
        }
    }
}

/// Shrinks a little under the finger, like a physical button.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// A thumbnail in a strip: a ring marks the one in use, a star a favourite.
struct StripThumb: View {
    let image: Image?
    let selected: Bool
    let favorite: Bool
    var side: CGFloat = 52

    var body: some View {
        Group {
            if let image {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Studio.surface)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Studio.hairline, lineWidth: 0.5)
        }
        .padding(3)
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Studio.accent, lineWidth: 2)
            }
        }
        .overlay(alignment: .topTrailing) {
            if favorite { FavoriteStar() }
        }
        .animation(.snappy(duration: 0.2), value: favorite)
    }
}
