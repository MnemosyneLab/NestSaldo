import SwiftUI

extension DirectoryKind {
    var defaultIcon: String {
        switch self {
        case .member: "user"
        case .institution: "bank"
        case .group: "folder"
        }
    }
}

func directoryFailureText(_ error: Error, strings: AppLocalization, fallback: String) -> String {
    guard let failure = error as? DirectoryFailure else { return strings.directory(fallback) }
    switch (failure.code, failure.field) {
    case ("conflict", "memberId"): return strings.directory("ownerConflict")
    case ("conflict", nil): return strings.directory("lastMember")
    case ("validation", "name"):
        if let limit = failure.maxLength { return strings.directory("longName", strings.count(limit)) }
        return strings.directory("nameRequired")
    case ("validation", "institutionType"): return strings.directory("institutionTypeRequired")
    case ("validation", "iconKey"): return strings.directory("invalidIcon")
    case ("not_found", _): return strings.directory("notFound")
    default: return strings.directory(fallback)
    }
}

struct DirectoryEditor: View {
    let paths: LedgerPaths
    let kind: DirectoryKind
    let existing: DirectoryEntry?
    let data: DirectoryPageData
    let strings: AppLocalization
    let creationNote: String?
    let saved: (DirectoryEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var name: String
    @State private var iconKey: String
    @State private var institutionType: String
    @State private var submitting = false
    @State private var error: Error?

    init(paths: LedgerPaths, kind: DirectoryKind, existing: DirectoryEntry?, data: DirectoryPageData,
         strings: AppLocalization, creationNote: String? = nil, saved: @escaping (DirectoryEntry) -> Void) {
        self.paths = paths
        self.kind = kind
        self.existing = existing
        self.data = data
        self.strings = strings
        self.creationNote = creationNote
        self.saved = saved
        let type = existing?.institutionType ?? data.institutionTypes.first ?? ""
        _name = State(initialValue: existing?.name ?? "")
        _institutionType = State(initialValue: type)
        let initialIcon = kind == .institution && (existing == nil || existing?.automaticInstitutionIconType != nil)
            ? "" : existing?.iconKey ?? kind.defaultIcon
        _iconKey = State(initialValue: initialIcon)
    }

    private var automaticArtwork: EntityIcon.Artwork? {
        guard kind == .institution, existing == nil || existing?.automaticInstitutionIconType != nil else { return nil }
        return typeArtwork(institutionType)
    }

    private func typeArtwork(_ type: String) -> EntityIcon.Artwork {
        DirectoryIcons.institutionArtwork(data.defaultIconsByType[type] ?? kind.defaultIcon,
                                          id: existing?.id, automaticType: type)
    }

    var body: some View {
        EditorSheet(title: strings.directory((existing == nil ? "add." : "edit.") + kind.rawValue),
                    issueField: error != nil ? "error" : nil, busy: submitting, dismissLocked: submitting,
                    preferredWidth: 400, scrollHeight: 320) {
            ResponsiveFormRows(labelWidth: 106, minimumSideBySideWidth: 352) {
                VStack(alignment: .leading, spacing: 9) {
                    if let creationNote {
                        Text(creationNote).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent(strings.directory("name")) {
                        TextField(strings.directory("name"), text: $name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .focused($nameFocused)
                            .accessibilityIdentifier("directory-name")
                    }
                    if kind == .institution {
                        if existing == nil {
                            FormPickerRow(title: strings.directory("institutionType"), selection: $institutionType,
                                          options: data.institutionTypes, accessibilityID: "directory-institution-type",
                                          optionImage: DirectoryIcons.institutionTypeMenuImage) {
                                strings.directory("type." + $0)
                            }
                        } else if !institutionType.isEmpty {
                            LabeledContent(strings.directory("institutionType"), value: strings.directory("type." + institutionType))
                        }
                    }
                    LabeledContent(strings.directory("icon")) {
                        DirectoryIconPicker(available: data.icons, allowBanks: kind == .institution,
                                            kind: .directory(kind, id: existing?.id),
                                            inheritedArtwork: automaticArtwork, strings: strings, key: $iconKey)
                    }
                }
            }
            .padding(.vertical, 3)
        } banner: {
            if let error {
                FormIssueBanner(message: directoryFailureText(error, strings: strings, fallback: existing == nil ? "createError" : "updateError"),
                                id: "directory-editor-error", focus: $errorFocused)
            }
        } footer: {
            HStack {
                Button(strings.directory("cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if submitting { ProgressView().controlSize(.small) }
                Button(strings.directory(existing == nil ? "add" : "save"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("directory-save")
            }
            .disabled(submitting)
        }
        .onAppear { nameFocused = true }
    }

    private func save() {
        guard !submitting else { return }
        submitting = true
        error = nil
        Task { @MainActor in
            defer { submitting = false }
            do {
                let entry: DirectoryEntry
                if let existing {
                    entry = try await DirectoryClient.edit(paths: paths, kind: kind, id: existing.id,
                                                           name: name, iconKey: iconKey)
                } else {
                    entry = try await DirectoryClient.create(paths: paths, kind: kind, name: name, iconKey: iconKey,
                                                             institutionType: kind == .institution ? institutionType : nil)
                }
                saved(entry)
                dismiss()
            } catch {
                self.error = error
                nameFocused = true
            }
        }
    }
}
