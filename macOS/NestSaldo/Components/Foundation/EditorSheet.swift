import SwiftUI

struct EditorSheet<Field: Hashable, Content: View, Banner: View, Footer: View>: View {
    let title: String
    let issueField: Field?
    let busy: Bool
    let dismissLocked: Bool
    let preferredWidth: CGFloat
    let scrollHeight: CGFloat
    var maxWidth: CGFloat = 550
    var titleID: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let banner: () -> Banner
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(titleID ?? "", isEnabled: titleID != nil)
            Divider()
            ScrollViewReader { proxy in
                VerticalScrollView { content() }
                    .frame(maxHeight: scrollHeight)
                    .disabled(busy)
                    .onChange(of: issueField) { _, field in
                        if let field { proxy.scrollTo(field, anchor: .center) }
                    }
            }
            banner()
            Divider()
            footer()
        }
        .padding(20)
        .frame(minWidth: 390, idealWidth: preferredWidth, maxWidth: max(preferredWidth, maxWidth))
        .interactiveDismissDisabled(dismissLocked)
    }
}

struct ReviewFooter: View {
    let strings: AppLocalization
    let id: String
    let reviewing: Bool
    let busy: Bool
    let uncertain: Bool
    let canPreview: Bool
    let confirmationFocus: FocusState<Bool>.Binding
    let cancel: () -> Void
    let edit: () -> Void
    let preview: () -> Void
    let confirm: () -> Void
    var previewTitle: String? = nil
    var previewID: String? = nil
    var confirmTitle: String? = nil
    var confirmID: String? = nil

    var body: some View {
        HStack {
            Button(strings.catalog("catalog.cancel"), action: cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier(id + "-cancel")
                .disabled(busy || uncertain)
            if reviewing && !uncertain {
                Button(strings.reviewAction(.edit), action: edit)
                    .accessibilityIdentifier(id + "-back")
                    .disabled(busy)
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if reviewing {
                Button(confirmTitle ?? strings.reviewAction(uncertain ? .retryConfirm : .confirm), action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .focused(confirmationFocus)
                    .accessibilityIdentifier(confirmID ?? id + "-confirm")
                    .disabled(busy)
            } else {
                Button(previewTitle ?? strings.reviewAction(.preview), action: preview)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(previewID ?? id + "-preview")
                    .disabled(busy || !canPreview)
            }
        }
    }
}

struct FormIssueBanner: View {
    let message: String
    let id: String
    let focus: AccessibilityFocusState<Bool>.Binding

    var body: some View {
        InlineErrorBanner(message: message)
            .accessibilityIdentifier(id)
            .accessibilityFocused(focus)
    }
}
