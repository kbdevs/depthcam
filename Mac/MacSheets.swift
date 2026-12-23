import SwiftUI

// The catalogues are iPhone Duo's too, when it's open (see `DepthLensView`).

/// Where the search field goes: the Mac's toolbar, or the iPhone's navigation bar.
private let searchPlacement: SearchFieldPlacement = {
    #if os(macOS)
    .toolbar
    #else
    .automatic
    #endif
}()

/// How to bring up a row's menu, such as Add to Favourites.
private let menuGesture: String = {
    #if os(macOS)
    "Right-click"
    #else
    "Touch and hold"
    #endif
}()

extension View {
    /// The Mac's sheets size to their content within these bounds; iPhone sheets fill their space.
    func catalogueFrame(minWidth: CGFloat, idealWidth: CGFloat, minHeight: CGFloat, idealHeight: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: minWidth, idealWidth: idealWidth, minHeight: minHeight, idealHeight: idealHeight)
        #else
        self
        #endif
    }
}

/// Every lens, grouped by kind, with the flower-and-lights sample through each.
struct MacLensCatalogue: View {
    @ObservedObject var model: DepthLensModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var favoriteLenses: [LensSpec] {
        model.favorites.compactMap { key in LensCatalog.all.first { model.favoriteKey(for: $0) == key } }
    }

    private var filtered: [LensSpec] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return LensCatalog.all }
        return LensCatalog.all.filter { lens in
            let text = "\(lens.maker) \(lens.name) \(lens.look ?? "") \(lens.categoryInfo.title) \(Int(lens.focalLength))mm".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Text("Every look in Depth Lens is one of these real lenses, recreated from its original design. Each picture shows the same flower and lights through that lens. \(menuGesture) a lens to add it to your favourites.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                    if !favoriteLenses.isEmpty {
                        Section("Favourites") {
                            ForEach(favoriteLenses) { row($0) }
                        }
                    }
                }
                ForEach(LensCategory.allCases) { category in
                    let lenses = filtered.filter { $0.categoryInfo == category }
                    if !lenses.isEmpty {
                        Section(category.title) {
                            ForEach(lenses) { row($0) }
                        }
                    }
                }
            }
            .animation(.snappy, value: model.favorites)
            .searchable(text: $query, placement: searchPlacement, prompt: "Search \(LensCatalog.all.count) lenses")
            .navigationTitle("All lenses")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .catalogueFrame(minWidth: 580, idealWidth: 620, minHeight: 600, idealHeight: 760)
    }

    private func row(_ lens: LensSpec) -> some View {
        let selected = lens.id == model.lens?.id
        let key = model.favoriteKey(for: lens)
        let favorite = model.isFavorite(key)
        return Button {
            model.setLens(lens)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                CatalogueThumbnail(image: BundledImage.named("lens-\(lens.id).jpg"), selected: selected)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if favorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Studio.accent)
                        }
                        Text(lens.displayName)
                            .fontWeight(selected ? .semibold : .regular)
                    }
                    if let look = lens.look, !look.isEmpty {
                        Text(look)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Text(lens.specLine)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: favorite ? "star.slash" : "star") {
                model.toggleFavorite(key)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Every film, grouped like a film fridge, with the current photo through each, and your own films.
struct MacFilmCatalogue: View {
    @ObservedObject var model: DepthLensModel
    @ObservedObject var editor: MacEditorState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var currentID: String { model.currentFilmChoiceID(myFilms: editor.myFilms) }

    private var favoriteFilms: [FilmPreset] {
        model.favorites.compactMap { key in FilmPresets.all.first { DepthLensModel.favoriteKey(film: $0) == key } }
    }

    private var filtered: [FilmPreset] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return FilmPresets.all }
        return FilmPresets.all.filter { preset in
            let text = "\(preset.name) \(preset.description) \(preset.category.title) \(Self.effectsLine(preset.effects))".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Text("Each film starts from your photo without the camera's processing, then adds that film's colour, grain and glow. The pictures show your photo through each one. \(menuGesture) a film to add it to your favourites.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                    row(nil)
                    if !editor.myFilms.isEmpty {
                        Section("My films") {
                            ForEach(editor.myFilms) { mineRow($0) }
                        }
                    }
                    if !favoriteFilms.isEmpty {
                        Section("Favourites") {
                            ForEach(favoriteFilms) { row($0) }
                        }
                    }
                }
                ForEach(FilmCategory.allCases) { category in
                    let presets = filtered.filter { $0.category == category }
                    if !presets.isEmpty {
                        Section(category.title) {
                            ForEach(presets) { row($0) }
                        }
                    }
                }
                Section {
                    NavigationLink("Credits and licences") { MacFilmCredits() }
                } footer: {
                    Text("Film names describe the stock each preset imitates. Depth Lens isn't made by or affiliated with Kodak, Fujifilm, Ilford, Polaroid, Agfa, Rollei or any other film maker.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .animation(.snappy, value: model.favorites)
            .searchable(text: $query, placement: searchPlacement, prompt: "Search \(FilmPresets.all.count) films")
            .navigationTitle("All films")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .catalogueFrame(minWidth: 580, idealWidth: 620, minHeight: 600, idealHeight: 760)
    }

    /// A film, or nil for the photo as the camera made it.
    private func row(_ preset: FilmPreset?) -> some View {
        let choice = preset.map { FilmChoice.preset($0) } ?? .asShot
        let selected = choice.id == currentID
        let key = choice.favoriteKey
        let favorite = key.map(model.isFavorite) ?? false
        let effects = preset.map { Self.effectsLine($0.effects) } ?? ""
        return Button {
            editor.choose(choice, model: model)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                CatalogueThumbnail(image: model.filmPreviews[preset?.id ?? "iphone"], selected: selected)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if favorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(Studio.accent)
                        }
                        Text(preset?.name ?? "As shot")
                            .fontWeight(selected ? .semibold : .regular)
                    }
                    Text(preset?.description ?? "The photo as your camera processed it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if !effects.isEmpty {
                        Text(effects)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canUseFilm && preset != nil)
        .contextMenu {
            if let key {
                Button(favorite ? "Remove from Favourites" : "Add to Favourites", systemImage: favorite ? "star.slash" : "star") {
                    model.toggleFavorite(key)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A film of your own: its colour's preview, what it's based on and its effects.
    private func mineRow(_ film: MyFilm) -> some View {
        let choice = FilmChoice.mine(film)
        let selected = choice.id == currentID
        let effects = Self.effectsLine(film.effects)
        return Button {
            editor.choose(choice, model: model)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                CatalogueThumbnail(image: model.filmPreviews[film.baseID], selected: selected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(film.name)
                        .fontWeight(selected ? .semibold : .regular)
                    Text("Based on \(film.base?.name ?? "a film")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !effects.isEmpty {
                        Text(effects)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canUseFilm)
        .contextMenu {
            Button("Delete", systemImage: "trash", role: .destructive) { editor.delete(film) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The preset's effects in plain words: "Grain · Red glow · Dark corners".
    static func effectsLine(_ effects: FilmEffects) -> String {
        var parts: [String] = []
        if effects.grain >= 0.6 { parts.append("Heavy grain") } else if effects.grain >= 0.35 { parts.append("Grain") } else if effects.grain > 0 { parts.append("Fine grain") }
        if effects.halation >= 0.3 { parts.append("Red glow") }
        if effects.bloom >= 0.2 { parts.append("Soft glow") }
        if effects.vignette >= 0.15 { parts.append("Dark corners") }
        return parts.joined(separator: " · ")
    }
}

private struct CatalogueThumbnail: View {
    let image: CGImage?
    let selected: Bool

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Studio.surface)
                    .overlay { Image(systemName: "camera.aperture").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Studio.accent : Studio.hairline, lineWidth: selected ? 2 : 0.5)
        }
        .accessibilityHidden(true)
    }
}

/// Who made the film colours, and the licences they come with. The licences ask to be shown.
struct MacFilmCredits: View {
    private var credits: [String] {
        var seen = Set<String>()
        return FilmPresets.all.compactMap(\.credit).filter { seen.insert($0).inserted }
    }

    private var licences: [URL] {
        guard let folder = FilmPresets.folder?.appendingPathComponent("LICENSES"),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var body: some View {
        List {
            Section {
                ForEach(credits, id: \.self) { credit in
                    Text(credit)
                }
            } header: {
                Text("Film colours")
            } footer: {
                Text("The colour tables were resampled to 33 × 33 × 33 for Depth Lens, and their names, descriptions, grain and glow are Depth Lens's own. The colour tables keep their licences; your photos and the app's code are not covered by them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Licences") {
                ForEach(licences, id: \.self) { url in
                    NavigationLink(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")) {
                        ScrollView {
                            Text((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                        .navigationTitle(url.deletingPathExtension().lastPathComponent)
                    }
                }
            }
        }
        .navigationTitle("Credits")
    }
}

#if os(macOS)
/// The credits on their own, from the Film menu.
struct MacFilmCreditsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MacFilmCredits()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 520, idealHeight: 640)
    }
}

/// How it works, in plain words, with the Mac's clicks and keys.
struct MacHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("photo", "Open a photo",
                        "Choose Open in the File menu, drop a photo on the window or the Dock icon, or pick one from Photos. Photos with something close to the camera work best. RAW files work too.")
                    row("viewfinder", "Click what should stay sharp",
                        "Depth Lens works out how far away everything is. What you click stays sharp, and things get blurrier the farther they are from it. Drag to move the focus.")
                    row("camera.filters", "Choose a look",
                        "Portrait is great for people. Night lights suits photos with lights in the background. Dreamy and Soft glow give a softer feel. ⌘← and ⌘→ step through the looks.")
                    row("camera.aperture", "Set the blur",
                        "Slide Aperture toward its smallest number (wide open) for a blurrier background, or toward f/16 to keep more of it sharp. ⌘[ and ⌘] step through the stops.")
                    row("film", "Add a film",
                        "Each film takes your photo back to the light before the camera's processing, then adds a film's colour, grain and glow. Strength sets how much. RAW photos start from completely unprocessed light.")
                    row("arrow.up.left.and.arrow.down.right", "Zoom and crop",
                        "Pinch on the trackpad, or hold ⌘ and scroll, to zoom in. Scroll to move around. What you see is what's saved. ⌘0 shows the whole photo again.")
                    row("square.split.2x1", "Compare",
                        "Hold Space, or press and hold on the photo, to see your original.")
                    row("star", "Favourites",
                        "Right-click a look or a film to make it a favourite. Favourites come first.")
                    row("square.and.arrow.down", "Save",
                        "Save to Photos adds a full-quality copy to your library, and Export saves a JPEG wherever you like. Your original stays as it was.")
                }
                Section("Why it looks real") {
                    Text("Every look is a real camera lens, recreated from its original design, piece of glass by piece of glass. That's why each one blurs, glows and darkens the corners in its own way.")
                        .padding(.vertical, 4)
                }
                Section("For photographers") {
                    Text("Aperture is the lens's own, in third stops from wide open to f/16. Each look is a lens ray-traced from its patent prescription; About This Lens in the Lens menu shows its design, bokeh across the frame and vignetting. Depth comes from Apple's Depth Pro 2 at 1536 × 1152, and blur edges are matched to your photo pixel by pixel.")
                        .padding(.vertical, 4)
                }
            }
            .navigationTitle("How Depth Lens works")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 600, idealHeight: 720)
    }

    private func row(_ systemImage: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Studio.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
#endif
