// SPDX-License-Identifier: GPL-3.0-or-later

/// One Settings page's unsaved edits: a copy of the page's values that only takes effect when the page
/// is saved (SecuritySpy-style Save button).
///
/// `base` is what is in effect now; `value` is what the page shows and edits.
struct SettingsDraft<Value: Equatable & Sendable>: Equatable, Sendable {
    private(set) var base: Value
    var value: Value

    init(_ value: Value) {
        base = value
        self.value = value
    }

    var hasUnsavedChanges: Bool { value != base }

    /// The values changed somewhere else (menu bar, onboarding, another window). A page with nothing
    /// unsaved follows them; a page with unsaved edits keeps the edits, and drops the "unsaved" mark if
    /// the edits now match what is in effect.
    ///
    /// `reconcile(edits, live)` lets a page with unsaved edits pick up items added or deleted elsewhere
    /// (a zone drawn on the main window) while keeping its edits to the others.
    mutating func rebase(_ live: Value, reconcile: ((Value, Value) -> Value)? = nil) {
        if !hasUnsavedChanges {
            value = live
        } else if let reconcile {
            value = reconcile(value, live)
        }
        base = live
    }

    /// Don't Save / Revert: back to what is in effect.
    mutating func revert() { value = base }

    /// After saving: `saved` is what actually took effect (it may differ from `value`, e.g. clamped or
    /// refused by the system), and the page shows that.
    mutating func markSaved(_ saved: Value) {
        base = saved
        value = saved
    }
}
