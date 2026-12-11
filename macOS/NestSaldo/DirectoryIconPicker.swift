import AppKit
import SwiftUI

private enum DirectoryIconCategory: String {
    case symbols = "genericIcons"
    case banks = "bankLogos"
    case institutionLogos
    case avatars = "memberAvatars"
}

struct DirectoryIconPicker: View {
    let available: [String]
    let allowBanks: Bool
    let kind: DirectoryIcons.Kind
    var inheritedKey: String? = nil
    var inheritedArtwork: EntityIcon.Artwork? = nil
    let strings: AppLocalization
    @Binding var key: String
    @Environment(\.fillsFormControlColumn) private var fillsColumn
    @State private var presentation: Presentation?

    private struct Presentation: Identifiable {
        let id = UUID()
        let category: DirectoryIconCategory
    }

    private var categories: [DirectoryIconCategory] {
        if kind.allowsInstitutionLogos, available.contains(where: { DirectoryIcons.institutionLogo($0) != nil }) {
            return [.symbols, .banks, .institutionLogos]
        }
        if allowBanks { return [.symbols, .banks] }
        if kind.allowsMemberAvatars, available.contains(where: { DirectoryIcons.memberAvatars[$0] != nil }) {
            return [.symbols, .avatars]
        }
        return [.symbols]
    }
    private var displayKey: String { key.isEmpty ? inheritedKey ?? kind.fallback : key }
    private var automaticArtwork: EntityIcon.Artwork? {
        inheritedArtwork ?? inheritedKey.map { DirectoryIcons.artwork($0, kind: kind) }
    }
    private var displayName: String {
        if key.isEmpty, automaticArtwork != nil { return strings.directory("automaticIcon") }
        return DirectoryIcons.name(displayKey, strings)
    }

    var body: some View {
        Button {
            let category: DirectoryIconCategory
            if categories.contains(.avatars), DirectoryIcons.memberAvatars[displayKey] != nil {
                category = .avatars
            } else if categories.contains(.institutionLogos), DirectoryIcons.institutionLogo(displayKey) != nil {
                category = .institutionLogos
            } else if allowBanks, DirectoryIcons.bank(displayKey) != nil {
                category = .banks
            } else {
                category = .symbols
            }
            presentation = Presentation(category: category)
        } label: {
            HStack {
                EntityIcon(artwork: (key.isEmpty ? automaticArtwork : nil) ?? DirectoryIcons.artwork(displayKey, kind: kind))
                Text(displayName).lineLimit(1)
                if fillsColumn { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(strings.directory("icon"))
        .accessibilityValue(displayName)
        .accessibilityIdentifier("directory-icon")
        .popover(item: $presentation, arrowEdge: .bottom) { item in
            DirectoryIconChoices(available: available, categories: categories, kind: kind, inheritedArtwork: automaticArtwork,
                                 strings: strings, key: key, category: item.category,
                                 cancel: { presentation = nil }) { choice in
                key = choice
                presentation = nil
            }
        }
    }
}

private struct DirectoryIconChoices: View {
    let available: [String]
    let categories: [DirectoryIconCategory]
    let kind: DirectoryIcons.Kind
    let inheritedArtwork: EntityIcon.Artwork?
    let strings: AppLocalization
    let key: String
    @State var category: DirectoryIconCategory
    let cancel: () -> Void
    let choose: (String) -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.themePalette) private var palette

    private struct ChoiceSection: Identifiable {
        let id: String
        var title: String? = nil
        let keys: [String]
    }

    private var selectedKey: String { DirectoryIcons.bank(key)?.key ?? key }
    private var sections: [ChoiceSection] {
        let needle = DirectoryIcons.folded(query)
        let scope: [DirectoryIconCategory] = if !needle.isEmpty, categories.contains(.institutionLogos) {
            [.institutionLogos, .banks, .symbols]
        } else {
            [category]
        }
        return scope.flatMap { sections(in: $0, matching: needle, showsTitle: scope.count > 1) }
            .filter { !$0.keys.isEmpty }
    }

    private func sections(in category: DirectoryIconCategory, matching needle: String, showsTitle: Bool) -> [ChoiceSection] {
        let ids: [String]
        switch category {
        case .banks:
            let allowed = Set(available)
            ids = DirectoryIcons.banks.filter { $0.kind == "symbol" && allowed.contains($0.key) }.map(\.key)
        case .institutionLogos:
            let allowed = Set(available)
            let logos = DirectoryIcons.institutionLogos.filter { allowed.contains($0.key) && matches($0.key, needle: needle) }
            return DirectoryIcons.InstitutionLogoGroup.allCases.map { group in
                ChoiceSection(id: group.rawValue, title: strings.directory("institutionLogoGroup." + group.rawValue),
                              keys: logos.filter { $0.group == group }.map(\.key))
            }
        case .symbols:
            ids = available.filter { DirectoryIcons.symbols[$0] != nil || DirectoryIcons.hasCryptoArtwork($0) }
        case .avatars:
            let avatars = available.filter { id in
                guard DirectoryIcons.memberAvatars[id] != nil else { return false }
                return needle.isEmpty || DirectoryIcons.folded(id).contains(needle)
                    || DirectoryIcons.folded(DirectoryIcons.name(id, strings)).contains(needle)
            }
            return [ChoiceSection(id: category.rawValue, keys: avatars)]
        }
        return [ChoiceSection(id: category.rawValue, title: showsTitle ? strings.directory(category.rawValue) : nil,
                              keys: ids.filter { matches($0, needle: needle) })]
    }

    private func matches(_ id: String, needle: String) -> Bool {
        needle.isEmpty || DirectoryIcons.searchAliases[id]?.contains(needle) == true
    }

    var body: some View {
        let visibleSections = sections
        VStack(alignment: .leading, spacing: 10) {
            if categories.count > 1 {
                GlassSegmentedPicker(title: strings.directory("iconCategory"), selection: $category,
                                     options: categories, accessibilityID: "directory-icon-category") {
                    let key = $0 == .banks && categories.contains(.institutionLogos) ? "bankLogosShort" : $0.rawValue
                    return strings.directory(key)
                }
            }
            InlineSearchField(placeholder: strings.directory("searchIcons"), text: $query,
                              clearLabel: strings.catalog("catalog.clear"), accessibilityID: "directory-icon-search")
                .focused($searchFocused)
            if let inheritedArtwork {
                Button {
                    choose("")
                } label: {
                    HStack {
                        EntityIcon(artwork: inheritedArtwork)
                        Text(strings.directory("automaticIcon"))
                        Spacer()
                        if key.isEmpty { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .interactiveRow(cornerRadius: 6)
                    .themedSelection(key.isEmpty, cornerRadius: 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(key.isEmpty ? .isSelected : [])
                .accessibilityIdentifier("directory-icon-automatic")
            }
            if visibleSections.isEmpty {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView(strings.directory("noIcons"), systemImage: "square.grid.2x2")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                VerticalScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], alignment: .leading, spacing: 5) {
                        ForEach(visibleSections) { section in
                            Section {
                                ForEach(section.keys, id: \.self) { choice($0) }
                            } header: {
                                if let title = section.title {
                                    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, 4)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                        }
                    }
                }
                .id(category)
            }
        }
        .padding(12)
        .frame(width: categories.contains(.institutionLogos) ? 390 : 320, height: 330)
        .defaultFocus($searchFocused, true)
        .onExitCommand(perform: cancel)
    }

    private func choice(_ id: String) -> some View {
        let selected = id == selectedKey
        return Button {
            choose(id)
        } label: {
            VStack(spacing: 4) {
                EntityIcon(artwork: DirectoryIcons.artwork(id, kind: kind),
                           size: DirectoryIcons.institutionLogo(id) != nil || DirectoryIcons.bank(id) != nil ? 30 : 26)
                Text(DirectoryIcons.name(id, strings))
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .interactiveRow(cornerRadius: 7)
            .themedSelection(selected, cornerRadius: 7)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.selectionOutline, lineWidth: palette.increasedContrast ? 1.5 : 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("directory-icon-" + id)
    }
}
