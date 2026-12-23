import SwiftUI

/// A tooltip, with its keyboard shortcut on the Mac.
private func tip(_ text: String, shortcut: String) -> String {
    #if os(macOS)
    "\(text) (\(shortcut))"
    #else
    text
    #endif
}

/// How to bring up a card's menu, such as Add to Favourites.
private let menuGesture: String = {
    #if os(macOS)
    "Right-click"
    #else
    "Touch and hold"
    #endif
}()

/// The left column: the lens and its aperture, then the film and its strength, as pictures and
/// sliders. Save and Export stay pinned at the bottom. (How the photo is shown, such as the depth
/// map, is in the toolbar over the photo.) iPhone Duo shows it too, beside the photo, when it's open.
struct MacSettingsColumn: View {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState
    @State private var nameDraft = ""
    @State private var renameDraft = ""
    private let grid = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4)
    /// Films in the grid besides As shot and the All films tile: three rows in all.
    private static let filmsShown = 10

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    lensSection
                    apertureSection
                        .padding(.top, 16)
                    if let lensControl = model.lens?.control {
                        controlSection(lensControl)
                            .padding(.top, 14)
                    }
                    divider
                    filmSection
                    strengthSection
                        .padding(.top, 16)
                    effectsSection
                        .padding(.top, 18)
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 16)
            }
            .disabled(!model.canEdit)
            saveBar
        }
        .animation(.snappy(duration: 0.22), value: model.favorites)
    }

    private var divider: some View {
        Rectangle()
            .fill(Studio.hairline)
            .frame(height: 1)
            .padding(.vertical, 16)
    }

    /// "LENS ······ Portrait": the setting's name, and its value in viewfinder yellow.
    private func header(_ title: String, value: String? = nil, mono: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .kerning(1.5)
                .foregroundStyle(.white.opacity(0.45))
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(.system(size: 13, weight: .semibold, design: mono ? .monospaced : .default))
                    .foregroundStyle(model.canEdit ? Studio.accent : .white.opacity(0.4))
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
        }
    }

    /// The values at either end of a slider.
    private func ends(_ low: String, _ high: String) -> some View {
        HStack {
            Text(low)
            Spacer(minLength: 8)
            Text(high)
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.4))
    }

    private func favoriteButton(_ key: String) -> some View {
        let on = model.isFavorite(key)
        return Button(on ? "Remove from Favourites" : "Add to Favourites", systemImage: on ? "star.slash" : "star") {
            model.toggleFavorite(key)
        }
    }

    // MARK: Lens

    private var lensSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .trailing, spacing: 2) {
                header("Lens", value: model.lensTitle)
                // The real lens behind the look, for the photographers, and its profile.
                Button {
                    editor.profileOpen = true
                } label: {
                    HStack(spacing: 4) {
                        Text(model.lens?.displayName ?? " ")
                            .lineLimit(1)
                        Image(systemName: "info.circle")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tip("About this lens: its design, bokeh and vignetting", shortcut: "⌘I"))
            }
            LazyVGrid(columns: grid, spacing: 8) {
                ForEach(model.lensChoices) { choice in
                    ThumbCard(title: choice.title, image: BundledImage.named(choice.thumbnailName),
                              selected: choice.id == model.currentLensChoiceID, favorite: model.isFavorite(choice.id)) {
                        model.choose(choice)
                    }
                    .contextMenu {
                        favoriteButton(choice.id)
                    }
                }
                ThumbCard(title: "All lenses", symbol: "square.grid.2x2") {
                    editor.lensCatalogueOpen = true
                }
                .help(tip("All \(LensCatalog.all.count) lenses, by kind", shortcut: "⇧⌘L"))
            }
        }
    }

    private var apertureSection: some View {
        let stops = model.apertureStops
        return VStack(alignment: .leading, spacing: 7) {
            header("Aperture", value: FNumber.text(model.aperture), mono: true)
            Slider(value: Binding(get: { Double(model.apertureIndex) },
                                  set: { model.setApertureStep(Int($0.rounded())) }),
                   in: 0...Double(max(stops.count - 1, 1)), step: 1)
                .sensoryFeedback(.levelChange, trigger: model.apertureIndex)
                .accessibilityLabel("Aperture")
                .accessibilityValue(FNumber.text(model.aperture))
            ends(stops.first.map { "\(FNumber.text($0)) · more blur" } ?? "",
                 stops.last.map { "less blur · \(FNumber.text($0))" } ?? "")
        }
    }

    /// A lens's own control, such as the glow of a soft-focus lens.
    private func controlSection(_ lensControl: LensSpec.Control) -> some View {
        let labels = friendlyLabels(lensControl)
        let low = lensControl.isTwoWay ? -1.0 : 0.0
        return VStack(alignment: .leading, spacing: 7) {
            header(labels.title, value: String(format: lensControl.isTwoWay ? "%+.1f" : "%.1f", model.control), mono: true)
            Slider(value: Binding(get: { model.control }, set: { model.setControl(($0 * 10).rounded() / 10, commit: false) }),
                   in: low...1, step: 0.1) { editing in
                if !editing { model.setControl(model.control, commit: true) }
            }
            .sensoryFeedback(.levelChange, trigger: model.control)
            .accessibilityLabel(labels.title)
            ends(labels.low, labels.high)
        }
    }

    /// Plain names for the lenses' mechanical controls.
    private func friendlyLabels(_ lensControl: LensSpec.Control) -> (title: String, low: String, high: String) {
        switch lensControl.name {
        case "Soft focus": ("Glow", "None", "Lots")
        case "Defocus control": ("Blur style", "Front", "Back")
        default: (lensControl.name, lensControl.lowLabel, lensControl.highLabel)
        }
    }

    // MARK: Film

    /// As shot, My films, favourites and the featured films, three rows in all, always keeping the
    /// film in use.
    private var filmTiles: [FilmChoice] {
        let all = model.filmChoices(myFilms: editor.myFilms)
        var shown = Array(all.prefix(Self.filmsShown + 1))
        let current = model.currentFilmChoiceID(myFilms: editor.myFilms)
        if !shown.contains(where: { $0.id == current }), let choice = all.first(where: { $0.id == current }) {
            shown[shown.count - 1] = choice
        }
        return shown
    }

    private var filmSection: some View {
        let current = model.currentFilmChoiceID(myFilms: editor.myFilms)
        return VStack(alignment: .leading, spacing: 8) {
            header("Film", value: model.filmTitle(myFilms: editor.myFilms))
            LazyVGrid(columns: grid, spacing: 8) {
                ForEach(filmTiles) { choice in
                    ThumbCard(title: choice.title, image: model.filmPreviews[choice.previewKey], badge: choice.isMine,
                              selected: choice.id == current, favorite: choice.favoriteKey.map(model.isFavorite) ?? false) {
                        editor.choose(choice, model: model)
                    }
                    .contextMenu {
                        filmMenu(choice)
                    }
                }
                ThumbCard(title: "All films", symbol: "film.stack") {
                    editor.filmCatalogueOpen = true
                }
                .help(tip("All \(FilmPresets.all.count) films, by kind", shortcut: "⇧⌘F"))
            }
            .disabled(!model.canUseFilm)
        }
    }

    @ViewBuilder
    private func filmMenu(_ choice: FilmChoice) -> some View {
        switch choice {
        case .asShot:
            EmptyView()
        case .preset:
            if let key = choice.favoriteKey { favoriteButton(key) }
        case let .mine(film):
            Button("Rename…", systemImage: "pencil") {
                renameDraft = film.name
                editor.renamingFilm = film
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                editor.delete(film)
            }
        }
    }

    /// Off for As shot, and for Natural until it has effects, as there's nothing to blend.
    private var strengthSection: some View {
        let active = model.filmIsActive
        return VStack(alignment: .leading, spacing: 7) {
            header("Strength", value: "\(Int((model.filmStrength * 100).rounded()))%", mono: true)
            Slider(value: Binding(get: { model.filmStrength },
                                  set: { model.setFilmStrength(($0 * 20).rounded() / 20, commit: true) }),
                   in: 0...1, step: 0.05)
                .sensoryFeedback(.levelChange, trigger: model.filmStrength)
                .accessibilityLabel("Film strength")
            ends("Subtle", "Full")
        }
        .disabled(!active)
        .opacity(active ? 1 : 0.4)
    }

    // MARK: Film effects

    /// The film's grain, glow and corners, to fine-tune a preset or build your own from Natural.
    private var effectsSection: some View {
        let editable = model.film != nil && model.canUseFilm
        let edited = editor.editedMyFilm(model)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                header("Grain and glow")
                if model.filmEffects != nil, editable {
                    Button("Reset") {
                        if let film = model.film { model.setFilmEffects(film.effects, commit: true) }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Studio.accent)
                    .help("Back to \(model.film?.name ?? "the film")'s own grain and glow")
                }
            }
            effectRow("Grain", \.grain, help: "Film grain: the fine, sandy texture of film")
            effectRow("Grain size", \.grainSize, range: 0.4...2.0, help: "Fine like slow film, or coarse like fast film pushed in the darkroom") { value in
                value < 0.8 ? "Fine" : (value > 1.3 ? "Coarse" : "Medium")
            }
            effectRow("Halation", \.halation, help: "Halation: a red-orange glow around bright lights, from light bouncing off the back of the film")
            effectRow("Bloom", \.bloom, help: "Bloom: a soft glow around the highlights, like a diffusion filter")
            effectRow("Vignette", \.vignette, help: "Vignette: darker corners")
            HStack(spacing: 8) {
                Button {
                    nameDraft = "My \(model.film?.name ?? "film")"
                    editor.namingFilm = true
                } label: {
                    Label("Save as My Film…", systemImage: "plus")
                }
                .help("Keep this colour, grain and glow as your own film, first in the Film grid")
                if let edited {
                    Button {
                        editor.updateMyFilm(edited, model: model)
                    } label: {
                        Text("Update “\(edited.name)”")
                            .lineLimit(1)
                    }
                    .help("Save these changes to \(edited.name)")
                }
                Spacer(minLength: 0)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 2)
            if model.film == nil {
                Text("Choose a film to change its grain and glow. Natural starts from your plain photo.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(!editable)
        .opacity(editable ? 1 : 0.55)
        .alert("Save as My Film", isPresented: $editor.namingFilm) {
            TextField("Name", text: $nameDraft)
            Button("Save") { editor.saveMyFilm(named: nameDraft, model: model) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It keeps \(model.film?.name ?? "this film")'s colour with your grain and glow, and comes first under Film.")
        }
        .alert("Rename Film", isPresented: Binding(get: { editor.renamingFilm != nil },
                                                   set: { if !$0 { editor.renamingFilm = nil } })) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let film = editor.renamingFilm { editor.rename(film, to: renameDraft) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// One effect: its name, a slider, and its value. Live: the photo follows the slider.
    private func effectRow(_ title: String, _ keyPath: WritableKeyPath<FilmEffects, Double>, range: ClosedRange<Double> = 0...1,
                           help: String, text: ((Double) -> String)? = nil) -> some View {
        let value = model.currentFilmEffects[keyPath: keyPath]
        return HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 66, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { newValue in
                var effects = model.currentFilmEffects
                effects[keyPath: keyPath] = (newValue * 100).rounded() / 100
                model.setFilmEffects(effects, commit: true)
            }), in: range)
            .controlSize(.small)
            .accessibilityLabel(title)
            Text(text?(value) ?? "\(Int((value * 100).rounded()))")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(Studio.accent)
                .lineLimit(1)
                .frame(width: 44, alignment: .trailing)
        }
        .help(help)
    }

    // MARK: Saving

    /// Export and Save to Photos, always in reach at the bottom of the column.
    private var saveBar: some View {
        HStack(spacing: 8) {
            Button {
                editor.export(model)
            } label: {
                Text("Export…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(ActionButtonStyle(prominent: false))
            .disabled(!model.canExport)
            .help(tip("Save a full-size JPEG anywhere you like", shortcut: "⌘E"))
            .frame(width: 96)

            Button {
                if model.phase == .saved {
                    editor.showPhotos(model)
                } else {
                    editor.saveToPhotos(model)
                }
            } label: {
                Group {
                    switch model.phase {
                    case .saving: Text("Saving…")
                    case .saved: Label("Show in Photos", systemImage: "checkmark")
                    default: Label("Save to Photos", systemImage: "square.and.arrow.down")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ActionButtonStyle(prominent: true))
            .disabled(!(model.canExport || model.phase == .saved))
            .help(model.phase == .saved ? "Open Photos to see it" : tip("Add a full-size copy to your photo library", shortcut: "⌘S"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Studio.hairline)
                .frame(height: 1)
        }
    }
}

/// A square picture with its name along the bottom: a lens's sample, the photo through a film, or
/// a symbol for opening the full list.
struct ThumbCard: View {
    let title: String
    var image: CGImage?
    var symbol: String?
    /// Marks a film made on this Mac.
    var badge = false
    var selected = false
    var favorite = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        ZStack {
                            Studio.surface
                            if let symbol {
                                Image(systemName: symbol)
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.75))
                                    .offset(y: -6)
                            }
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    Text(title)
                        .font(.system(size: 10.5, weight: selected ? .bold : .semibold))
                        .foregroundStyle(selected ? Studio.accent : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                        .padding(.top, 16)
                        .padding(.bottom, 5)
                        .frame(maxWidth: .infinity)
                        .background {
                            if image != nil {
                                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                            }
                        }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Studio.accent : .white.opacity(hovering ? 0.45 : 0.12),
                                      lineWidth: selected ? 2 : (hovering ? 1 : 0.5))
                }
                .overlay(alignment: .topTrailing) {
                    if favorite { FavoriteStar() }
                }
                .overlay(alignment: .topLeading) {
                    if badge {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Studio.accent)
                            .padding(4)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(4)
                            .accessibilityHidden(true)
                    }
                }
                .scaleEffect(hovering && !selected ? 1.04 : 1)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 && isEnabled }
        .animation(.snappy(duration: 0.16), value: hovering)
        .help(symbol != nil ? title : (favorite ? "\(title), a favourite. \(menuGesture) to change." : "\(title). \(menuGesture) to favourite."))
        .accessibilityLabel(favorite ? "\(title), favourite" : title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The app's buttons for actions: viewfinder yellow with black text for the main one, quiet for the rest.
struct ActionButtonStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? .black : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(prominent ? AnyShapeStyle(Studio.accent) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(Capsule())
    }
}
