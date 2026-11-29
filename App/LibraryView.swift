// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Library window (PRD §6): thumbnails newest first, grouped by day, filter by zone and date,
/// click = select (⌘/⇧ to extend), double-click / Return / Space = large view, Delete = delete
/// (asks first), Export… / Show in Finder, and "Not a person" in the inspector.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<UUID> = []
    @State private var anchor: UUID?
    @State private var zoneFilter: UUID?
    @State private var dateFilter: DateFilter = .all
    @State private var day = Date()
    @State private var large: UUID?
    @State private var confirmDelete: Set<UUID> = []
    @State private var columns = 4
    @FocusState private var gridFocused: Bool
    @Environment(\.controlActiveState) private var activeState

    enum DateFilter: String, CaseIterable, Identifiable {
        case all, today, last7, last30, day
        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: "All dates"
            case .today: "Today"
            case .last7: "Last 7 days"
            case .last30: "Last 30 days"
            case .day: "On day…"
            }
        }
    }

    static let cellWidth: CGFloat = 210
    static let spacing: CGFloat = 10

    private var library: LibraryController { model.library }

    private var filtered: [SnapshotInfo] {
        let cal = Calendar.current
        let now = Date()
        let start: Date? = switch dateFilter {
        case .all: nil
        case .today: cal.startOfDay(for: now)
        case .last7: cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now))
        case .last30: cal.date(byAdding: .day, value: -29, to: cal.startOfDay(for: now))
        case .day: cal.startOfDay(for: day)
        }
        let end: Date? = dateFilter == .day ? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day)) : nil
        return library.snapshots.filter { s in
            (zoneFilter == nil || s.zoneID == zoneFilter) && (start.map { s.date >= $0 } ?? true) && (end.map { s.date < $0 } ?? true)
        }
    }

    private var groups: [(day: String, items: [SnapshotInfo])] {
        var out: [(String, [SnapshotInfo])] = []
        for s in filtered {
            if out.last?.0 == s.day { out[out.count - 1].1.append(s) } else { out.append((s.day, [s])) }
        }
        return out
    }

    /// Zones that appear in the library (a deleted zone's snapshots keep its name).
    private var zones: [(id: UUID, name: String)] {
        var seen = Set<UUID>()
        var out: [(UUID, String)] = []
        for s in library.snapshots where seen.insert(s.zoneID).inserted { out.append((s.zoneID, s.zoneName)) }
        return out.sorted { $0.1 < $1.1 }
    }

    var body: some View {
        let items = filtered
        VStack(spacing: 0) {
            if let error = library.lastError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    Text(error).font(.callout)
                    Spacer()
                    Button("Dismiss") { library.dismissError() }
                }
                .padding(8)
                .background(.yellow.opacity(0.15))
            }
            if !library.isLoaded {
                ProgressView("Loading snapshots…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView(library.snapshots.isEmpty ? "No snapshots yet" : "No snapshots match",
                                       systemImage: "photo.on.rectangle.angled",
                                       description: Text(library.snapshots.isEmpty
                                                         ? "A snapshot is saved each time a zone plays its sound (arm the alarm first)."
                                                         : "Change the zone or date filter."))
            } else {
                grid(items)
            }
            footer(items)
        }
        .frame(minWidth: 640, minHeight: 420)
        .toolbar { toolbar(items) }
        .inspector(isPresented: .constant(true)) {
            SnapshotInspector(selection: selection.compactMap(library.snapshot).sorted { $0.date > $1.date },
                              open: { large = $0.id }, delete: { confirmDelete = $0 })
                .inspectorColumnWidth(min: 240, ideal: 280, max: 400)
        }
        .sheet(item: Binding(get: { large.map(LargeID.init) }, set: { large = $0?.id })) { l in
            LargeSnapshotView(id: l.id, items: items, current: $large, delete: { confirmDelete = $0 })
                .environment(model)
        }
        .confirmationDialog(confirmDelete.count == 1 ? "Delete this snapshot?" : "Delete \(confirmDelete.count) snapshots?",
                            isPresented: Binding(get: { !confirmDelete.isEmpty }, set: { if !$0 { confirmDelete = [] } })) {
            Button("Delete", role: .destructive) {
                let ids = confirmDelete
                if let l = large, ids.contains(l) { large = nil }
                selection.subtract(ids)
                library.delete(ids)
                confirmDelete = []
            }
        } message: {
            Text("The JPEGs are removed from the library folder. This can't be undone.")
        }
        .onChange(of: library.snapshots.map(\.id)) { _, ids in
            let live = Set(ids)
            selection.formIntersection(live)
        }
    }

    private func grid(_ items: [SnapshotInfo]) -> some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cellWidth), spacing: Self.spacing)],
                              alignment: .leading, spacing: Self.spacing, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups, id: \.day) { g in
                            Section {
                                ForEach(g.items) { s in
                                    SnapshotCell(snapshot: s, selected: selection.contains(s.id))
                                        .id(s.id)
                                        .onTapGesture(count: 2) { selection = [s.id]; anchor = s.id; large = s.id }
                                        .simultaneousGesture(TapGesture().modifiers(.command).onEnded { toggle(s.id) })
                                        .simultaneousGesture(TapGesture().modifiers(.shift).onEnded { extend(to: s.id, in: items) })
                                        .onTapGesture { selection = [s.id]; anchor = s.id; gridFocused = true }
                                        .contextMenu { contextMenu(s) }
                                        .onDrag { NSItemProvider(contentsOf: library.url(s)) ?? NSItemProvider() }
                                }
                            } header: {
                                DayHeader(day: g.day, count: g.items.count)
                            }
                        }
                    }
                    .padding(Self.spacing)
                }
                .focusable()
                .focused($gridFocused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                    let step = switch press.key {
                    case .leftArrow: -1
                    case .rightArrow: 1
                    case .upArrow: -columns
                    default: columns
                    }
                    move(step, in: items, extend: press.modifiers.contains(.shift))
                    if let a = anchor { proxy.scrollTo(a) }
                    return .handled
                }
                .onKeyPress(keys: [.return, .space]) { _ in
                    guard selection.count == 1 else { return .ignored }
                    large = selection.first
                    return .handled
                }
                .onDeleteCommand { if !selection.isEmpty { confirmDelete = selection } }
                .onKeyPress(characters: ["a"]) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    selection = Set(items.map(\.id))
                    return .handled
                }
                .onAppear { gridFocused = true }
                // a modal panel (Export…) or another window takes the focus away: take it back
                .onChange(of: activeState) { _, state in if state == .key, large == nil { gridFocused = true } }
            }
            .onChange(of: geo.size.width, initial: true) { _, w in
                columns = max(1, Int((w - Self.spacing) / (Self.cellWidth + Self.spacing)))
            }
        }
    }

    @ViewBuilder private func contextMenu(_ s: SnapshotInfo) -> some View {
        let targets = selection.contains(s.id) ? selection.compactMap(library.snapshot) : [s]
        Button("Open") { large = s.id }
        Button(s.notPerson ? "Mark as a Person" : "Not a Person") { library.setNotPerson(s, !s.notPerson) }
        Divider()
        Button("Export…") { library.export(targets) }
        Button("Show in Finder") { library.revealInFinder(targets) }
        Divider()
        Button(targets.count == 1 ? "Delete…" : "Delete \(targets.count) Snapshots…", role: .destructive) {
            confirmDelete = Set(targets.map(\.id))
        }
    }

    @ToolbarContentBuilder private func toolbar(_ items: [SnapshotInfo]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Picker("Zone", selection: $zoneFilter) {
                Text("All zones").tag(UUID?.none)
                ForEach(zones, id: \.id) { z in Text(z.name).tag(UUID?.some(z.id)) }
            }
            .help("Show one zone only")
            Picker("Date", selection: $dateFilter) {
                ForEach(DateFilter.allCases) { Text($0.label).tag($0) }
            }
            .help("Show one period or day only")
            if dateFilter == .day {
                DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                    .labelsHidden()
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let chosen = selection.compactMap(library.snapshot)
            Button { library.export(chosen) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(chosen.isEmpty)
                .help("Copy the selected snapshots (full frame + crop) to a folder")
            Button { library.revealInFinder(chosen) } label: { Label("Show in Finder", systemImage: "folder") }
                .help("Show the selected snapshots (or the library folder) in Finder")
            Button { confirmDelete = selection } label: { Label("Delete", systemImage: "trash") }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(selection.isEmpty)
                .help("Delete the selected snapshots")
        }
    }

    private func footer(_ items: [SnapshotInfo]) -> some View {
        HStack(spacing: 12) {
            Text(items.count == library.snapshots.count ? "\(items.count) snapshots" : "\(items.count) of \(library.snapshots.count) snapshots")
            Text(LibraryController.megabytes(library.totalBytes))
            if !selection.isEmpty { Text("\(selection.count) selected") }
            if library.saving > 0 { ProgressView().controlSize(.small); Text("saving \(library.saving)…") }
            Spacer()
            Text("Keeps \(library.policyLabel)").help("Change in Settings → Snapshots")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    // MARK: - Selection

    private func toggle(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        anchor = id
    }

    private func extend(to id: UUID, in items: [SnapshotInfo]) {
        guard let a = anchor, let i = items.firstIndex(where: { $0.id == a }), let j = items.firstIndex(where: { $0.id == id }) else {
            selection = [id]; anchor = id
            return
        }
        selection = Set(items[min(i, j)...max(i, j)].map(\.id))
    }

    private func move(_ step: Int, in items: [SnapshotInfo], extend: Bool) {
        guard !items.isEmpty else { return }
        let current = anchor.flatMap { a in items.firstIndex { $0.id == a } }
        let next = current.map { min(max($0 + step, 0), items.count - 1) } ?? 0
        let id = items[next].id
        if extend { selection.insert(id) } else { selection = [id] }
        anchor = id
    }
}

private struct LargeID: Identifiable { let id: UUID }

private struct DayHeader: View {
    let day: String
    let count: Int

    var body: some View {
        HStack {
            Text(Self.title(day)).font(.headline)
            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background(.background.opacity(0.92))
    }

    private static let dayParser: DateFormatter = {
        let p = DateFormatter()
        p.dateFormat = "yyyy-MM-dd"
        return p
    }()

    static func title(_ day: String) -> String {
        guard let d = dayParser.date(from: day) else { return day }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(date: .complete, time: .omitted)
    }
}

/// One grid cell: thumbnail, zone colour, time, score.
private struct SnapshotCell: View {
    @Environment(AppModel.self) private var model
    let snapshot: SnapshotInfo
    let selected: Bool
    @State private var image: CGImage?

    var body: some View {
        let s = snapshot
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Rectangle().fill(.quaternary)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                        }
                    }
                    .clipped()
                if s.notPerson {
                    Text("Not a person").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.red, in: Capsule()).foregroundStyle(.white).padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3))
            HStack(spacing: 5) {
                Circle().fill(s.zoneColor.color).frame(width: 8, height: 8)
                Text(s.zoneName).lineLimit(1)
                Spacer(minLength: 4)
                Text(s.date.formatted(date: .omitted, time: .standard)).monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(selected ? .primary : .secondary)
        }
        .padding(3)
        .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .task(id: s.id) {
            let lib = model.library
            if let hit = lib.thumbnails.cached(s.id.uuidString) { image = hit; return }
            guard let url = lib.url(s) else { return }
            image = await lib.thumbnails.load(url, key: s.id.uuidString)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(s.zoneName), \(s.date.formatted())")
    }
}

/// Right-hand pane: the selected snapshot's crop + details + actions.
private struct SnapshotInspector: View {
    @Environment(AppModel.self) private var model
    let selection: [SnapshotInfo]
    let open: (SnapshotInfo) -> Void
    let delete: (Set<UUID>) -> Void

    var body: some View {
        let lib = model.library
        if selection.count == 1, let s = selection.first {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    FileImage(url: lib.cropURL(s)).frame(maxHeight: 260)
                        .onTapGesture(count: 2) { open(s) }
                    SnapshotDetails(snapshot: s)
                    NotAPersonButton(snapshot: s)
                    HStack {
                        Button("Open") { open(s) }
                        Button("Export…") { lib.export([s]) }
                        Button("Show in Finder") { lib.revealInFinder([s]) }
                    }
                    Button("Delete…", role: .destructive) { delete([s.id]) }
                }
                .padding()
            }
        } else if selection.isEmpty {
            ContentUnavailableView("No selection", systemImage: "photo", description: Text("Click a snapshot. Double-click (or Return) opens it large."))
        } else {
            VStack(spacing: 12) {
                Text("\(selection.count) snapshots selected").font(.headline)
                Text(LibraryController.megabytes(selection.reduce(0) { $0 + $1.bytes })).foregroundStyle(.secondary)
                Button("Export \(selection.count)…") { lib.export(selection) }
                Button("Delete \(selection.count)…", role: .destructive) { delete(Set(selection.map(\.id))) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SnapshotDetails: View {
    let snapshot: SnapshotInfo

    var body: some View {
        let s = snapshot
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            row("Time", s.date.formatted(date: .abbreviated, time: .standard))
            GridRow {
                Text("Zone").foregroundStyle(.secondary)
                HStack(spacing: 5) { Circle().fill(s.zoneColor.color).frame(width: 8, height: 8); Text(s.zoneName) }
            }
            row("Confidence", "\(Int((s.score * 100).rounded())) % (median)")
            if let sl = s.secondLookScore { row("Second look", "\(Int((sl * 100).rounded())) %") }
            row("Box", String(format: "%.0f × %.0f px at %.0f, %.0f", s.box.width * Double(s.width), s.box.height * Double(s.height),
                              s.box.minX * Double(s.width), s.box.minY * Double(s.height)))
            row("Sound", s.soundName.isEmpty ? "–" : s.soundName)
            row("Frame", "\(s.width) × \(s.height)\(s.isNight ? " · night" : "")")
        }
        .font(.callout)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
}

struct NotAPersonButton: View {
    @Environment(AppModel.self) private var model
    let snapshot: SnapshotInfo
    /// ⇧⌘N toggles it (large view only: one shortcut per window).
    var shortcut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if snapshot.notPerson {
                Button { model.library.setNotPerson(snapshot, false) } label: { Label("Marked “Not a person”: Undo", systemImage: "arrow.uturn.backward") }
                    .keyboardShortcut(shortcut ? KeyboardShortcut("n", modifiers: [.command, .shift]) : nil)
                Text("A still box at this spot is ignored from now on (Settings → Snapshots lists these).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button { model.library.setNotPerson(snapshot, true) } label: { Label("Not a Person", systemImage: "person.slash") }
                    .keyboardShortcut(shortcut ? KeyboardShortcut("n", modifiers: [.command, .shift]) : nil)
                    .help("Teach NotifyMotion that a still box here (a statue, plant, perch) isn't a person (Layer 7)")
                Text("Only boxes at the same spot that don't move are ignored; people walking through still count.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Snapshot opened large: full annotated frame, details, ←/→ for the neighbours, Esc closes.
private struct LargeSnapshotView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    let items: [SnapshotInfo]
    @Binding var current: UUID?
    let delete: (Set<UUID>) -> Void

    var body: some View {
        let lib = model.library
        let index = items.firstIndex { $0.id == (current ?? id) }
        VStack(spacing: 0) {
            if let index, let s = lib.snapshot(items[index].id) {
                HStack(alignment: .top, spacing: 16) {
                    FileImage(url: lib.url(s))
                        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        FileImage(url: lib.cropURL(s)).frame(width: 220, height: 220)
                        SnapshotDetails(snapshot: s)
                        NotAPersonButton(snapshot: s, shortcut: true)
                        Spacer()
                    }
                    .frame(width: 260)
                }
                .padding()
                HStack {
                    Button { step(-1, index) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0).help("Newer")
                    Button { step(1, index) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: []).disabled(index == items.count - 1).help("Older")
                    Text("\(index + 1) of \(items.count)").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Export…") { lib.export([s]) }
                    Button("Delete…", role: .destructive) { delete([s.id]) }
                        .keyboardShortcut(.delete, modifiers: [])
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding([.horizontal, .bottom])
            } else {
                ContentUnavailableView("Snapshot deleted", systemImage: "photo")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).padding()
            }
        }
        .frame(minWidth: 960, idealWidth: 1200, minHeight: 560, idealHeight: 720)
    }

    private func step(_ d: Int, _ i: Int) {
        let j = min(max(i + d, 0), items.count - 1)
        current = items[j].id
    }
}

/// A JPEG from the library folder, decoded off the main actor (screen-sized).
struct FileImage: View {
    let url: URL?
    var maxPixels = 2048
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(.quaternary)
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            guard let url else { return }
            let px = maxPixels
            image = await Task.detached(priority: .userInitiated) {
                SnapshotRenderer.thumbnail(of: url, maxPixels: px).map(ThumbnailCache.Box.init)
            }.value?.image
        }
    }
}

extension ZoneColor {
    var color: Color { Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b) }
}
