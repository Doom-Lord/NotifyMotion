// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Building blocks for the Settings window (SecuritySpy-style): plain sidebar with a tinted selection,
// each page a rounded card sized to its content, labels right-aligned with a colon in front of one
// column of controls, centred section headers, and a bottom bar with Save and a help button.

/// A page: the card (content + bottom bar), pinned to the top; scrolls only when taller than the window.
struct SettingsPage<Content: View>: View {
    /// nil = no Save button (the page acts immediately).
    var editor: (any SettingsPageEditor)?
    /// Shown by the 📖 button; nil hides it.
    var help: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                content
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity)
                SettingsBottomBar(editor: editor, help: help)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(SettingsColors.card))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(SettingsColors.cardBorder))
            .padding(10)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The page's controls: right-aligned "Label:" column + control column.
struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.columns)
            .frame(maxWidth: 620)
    }
}

/// A bold header over the control column with a thin line under the whole row.
struct SettingsSectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
                .frame(maxWidth: .infinity)
            Divider()
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// ⓘ next to a control: the longer explanation in a popover (instead of grey text under every section).
struct InfoButton: View {
    let text: String
    @State private var shown = false

    init(_ text: String) { self.text = text }

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle.fill")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel("More information")
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
    }
}

/// Centred Revert + Save (when the page has a draft), 📖 help at the trailing edge.
private struct SettingsBottomBar: View {
    let editor: (any SettingsPageEditor)?
    let help: String?
    @State private var helpShown = false

    var body: some View {
        if editor != nil || help != nil {
            VStack(spacing: 0) {
                Divider()
                ZStack {
                    if let editor {
                        VStack(spacing: 6) {
                            HStack(spacing: 12) {
                                Button("Revert") { editor.revert() }
                                    .disabled(!editor.hasUnsavedChanges)
                                Button { editor.save() } label: {
                                    Text("Save").frame(minWidth: 100)
                                }
                                .buttonStyle(.borderedProminent)
                                .keyboardShortcut("s", modifiers: .command)
                                .disabled(!editor.hasUnsavedChanges)
                            }
                            .controlSize(.large)
                            if let error = editor.saveError {
                                Text(error).font(.callout).foregroundStyle(.red)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                    if let help {
                        HStack {
                            Spacer()
                            Button { helpShown.toggle() } label: {
                                Image(systemName: "book")
                            }
                            .help("Help for this page")
                            .accessibilityLabel("Help")
                            .popover(isPresented: $helpShown, arrowEdge: .top) {
                                Text(help)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(width: 340, alignment: .leading)
                                    .padding(14)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
    }
}

/// The sidebar: icon + title rows, the selected one tinted in the accent colour; a dot marks pages
/// with unsaved changes. ↑/↓ move between pages.
struct SettingsSidebar: View {
    let panes: [SettingsPane]
    let selection: SettingsPane
    let unsaved: (SettingsPane) -> Bool
    let select: (SettingsPane) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(panes) { pane in
                    row(pane)
                }
            }
            .padding(10)
        }
        .frame(width: 220)
        .background(SettingsColors.sidebar)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            guard let i = panes.firstIndex(of: selection) else { return }
            switch direction {
            case .up where i > 0: select(panes[i - 1])
            case .down where i < panes.count - 1: select(panes[i + 1])
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }

    private func row(_ pane: SettingsPane) -> some View {
        let selected = pane == selection
        return Button { select(pane) } label: {
            HStack(spacing: 10) {
                Image(systemName: pane.icon)
                    .font(.system(size: 15))
                    .frame(width: 22)
                Text(pane.title)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if unsaved(pane) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                        .help("Unsaved changes")
                }
            }
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(unsaved(pane) ? "unsaved changes" : "")
    }
}

enum SettingsColors {
    static let sidebar = Color(nsColor: .controlBackgroundColor)
    static let content = Color(nsColor: .windowBackgroundColor)
    static let card = Color.primary.opacity(0.025)
    static let cardBorder = Color.primary.opacity(0.08)
}
