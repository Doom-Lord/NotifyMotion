// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation

/// A Settings page with a Save button: its edits wait in a draft until Save.
@MainActor
protocol SettingsPageEditor: AnyObject {
    var hasUnsavedChanges: Bool { get }
    /// Shown in the page's bottom bar after a Save that didn't fully take effect.
    var saveError: String? { get }
    func save()
    func revert()
}

/// The Settings window's pages with unsaved edits, and the "Save changes?" questions when leaving a
/// page or closing the window.
///
/// Editors live here (not in the page views) so a page's unsaved edits survive the page being swapped
/// out, e.g. when the main window jumps to another Settings page. They are made up front, so views
/// never create state while drawing.
@MainActor
@Observable
final class SettingsSession {
    let general: GeneralSettingsEditor
    private let editors: [SettingsPane: any SettingsPageEditor]
    @ObservationIgnored weak var window: NSWindow? {
        didSet { updateEditedMark() }
    }

    init(loginItem: LoginItemController) {
        general = GeneralSettingsEditor(login: loginItem)
        editors = [.general: general]
    }

    func hasUnsavedChanges(_ pane: SettingsPane) -> Bool { editors[pane]?.hasUnsavedChanges ?? false }

    var unsavedPanes: [SettingsPane] {
        SettingsPane.allCases.filter { hasUnsavedChanges($0) }
    }

    /// The dot in the window's close button.
    func updateEditedMark() {
        window?.isDocumentEdited = !unsavedPanes.isEmpty
    }

    /// Leaving `pane` for another page: asks Save / Don't Save / Cancel if it has unsaved edits, then
    /// calls `proceed` unless cancelled.
    func confirmLeaving(_ pane: SettingsPane, proceed: @escaping @MainActor () -> Void) {
        guard hasUnsavedChanges(pane) else { return proceed() }
        ask(about: [pane]) { ok in if ok { proceed() } }
    }

    /// Closing the window: false (and a question as a sheet) while any page has unsaved edits; the
    /// window closes once they are saved or dropped.
    func windowShouldClose(_ window: NSWindow) -> Bool {
        let panes = unsavedPanes
        guard !panes.isEmpty else { return true }
        ask(about: panes) { ok in
            // after the sheet has gone (closing while it is still attached does nothing); the question is
            // answered, so close without asking again
            if ok { DispatchQueue.main.async { window.close() } }
        }
        return false
    }

    private var asking = false

    private func ask(about panes: [SettingsPane], done: @escaping @MainActor (Bool) -> Void) {
        guard !asking else { return }
        let alert = NSAlert()
        alert.messageText = "Save the changes to \(Self.list(panes.map(\.title)))?"
        alert.informativeText = "If you don't save, your changes are lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[1].keyEquivalent = "d"
        alert.buttons[1].keyEquivalentModifierMask = .command
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            asking = false
            switch response {
            case .alertFirstButtonReturn:
                for p in panes { editors[p]?.save() }
                // a page whose Save didn't take (error shown in its bar) keeps the window open
                let failed = panes.first { editors[$0]?.saveError != nil || hasUnsavedChanges($0) }
                updateEditedMark()
                done(failed == nil)
            case .alertSecondButtonReturn:
                for p in panes { editors[p]?.revert() }
                updateEditedMark()
                done(true)
            default:
                done(false)
            }
        }
        asking = true
        if let window {
            alert.beginSheetModal(for: window) { r in MainActor.assumeIsolated { finish(r) } }
        } else {
            finish(alert.runModal())
        }
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}

/// Lets the Settings session veto closing the window, without taking the window's delegate away from
/// SwiftUI: every other delegate message goes on to SwiftUI's own delegate.
@MainActor
final class SettingsWindowCloseGuard: NSObject, NSWindowDelegate {
    nonisolated(unsafe) private weak var original: NSWindowDelegate?
    private let shouldClose: (NSWindow) -> Bool

    private init(original: NSWindowDelegate?, shouldClose: @escaping (NSWindow) -> Bool) {
        self.original = original
        self.shouldClose = shouldClose
    }

    /// Installs the guard once per window (it is kept alive by the window's associated object).
    static func install(on window: NSWindow, shouldClose: @escaping (NSWindow) -> Bool) {
        if window.delegate is SettingsWindowCloseGuard { return }
        let g = SettingsWindowCloseGuard(original: window.delegate, shouldClose: shouldClose)
        objc_setAssociatedObject(window, &associationKey, g, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        window.delegate = g
    }

    nonisolated(unsafe) private static var associationKey: UInt8 = 0

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard shouldClose(sender) else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        if let original, original.responds(to: selector) { return original }
        return super.forwardingTarget(for: selector)
    }
}
