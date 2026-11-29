// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Settings pages and sections (Detection, Camera connection, webcam, latest snapshot).

/// Settings → Detection: sensitivity preset, detect rate, debug overlay, live counts, model facts.
struct DetectionSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(DetectionController.self) private var detection

    var body: some View {
        Form {
            SensitivitySection()
            Section("Detector") {
                Stepper(value: Binding(get: { detection.settings.fps }, set: { detection.setFPS($0) }),
                        in: AppSettings.DetectionSettings.fpsRange) {
                    LabeledContent("Detect rate", value: "\(detection.settings.fps) fps")
                }
                .help("How many frames per second the person detector looks at. 5 is plenty for people walking; more costs CPU/energy.")
                Toggle("Debug overlay", isOn: Binding(get: { detection.settings.showDebugOverlay }, set: { detection.setShowDebugOverlay($0) }))
                    .help("Also show birds, low-score boxes, why each grey box doesn't count, the detect region and the detector's speed.")
                LabeledContent("Seeing now") { Text(seeingText).foregroundStyle(.secondary) }
            }
            ModelInfoSection()
        }
        .formStyle(.grouped)
    }

    private var seeingText: String {
        guard case .loaded = model.modelStatus else { return "model not loaded" }
        let persons = detection.personCount, birds = detection.birdCount
        var text = "\(persons) \(persons == 1 ? "person" : "people")"
        if !detection.zones.isEmpty { text += ", \(detection.countingCount) in zones" }
        if detection.settings.showDebugOverlay { text += " · \(birds) \(birds == 1 ? "bird" : "birds")" }
        return text
    }
}

/// Settings → Camera (IP camera): what is connected and how detection is fed.
struct IPCameraStatusSection: View {
    @Environment(CameraController.self) private var camera
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Section("Connection") {
            LabeledContent("Camera", value: RTSPURL.host(of: camera.settings.rtsp.url) ?? "—")
            if camera.previewStats.width > 0 {
                LabeledContent("Main stream", value: "\(camera.previewStats.width)×\(camera.previewStats.height)")
            }
            LabeledContent("Detect stream") { Text(detectText).foregroundStyle(.secondary) }
            Button("Log In Again…") {
                camera.showLoginSheet()
                openWindow(id: WindowID.main)   // the login sheet is on the main window
            }
        }
    }

    private var detectText: String {
        switch camera.detectStream {
        case .sameAsPreview: "main stream"
        case .probing: "looking for sub-stream…"
        case .separate(_, let w, let h): "sub-stream \(w)×\(h)"
        case .availableButOff(let w, let h): "main (sub-stream \(w)×\(h) available)"
        case .notFound(let why): "main stream (\(why.lowercased()))"
        }
    }
}

struct WebcamSection: View {
    @Environment(CameraController.self) private var camera

    var body: some View {
        if camera.webcams.isEmpty {
            Text("No webcam connected.").foregroundStyle(.secondary)
        } else {
            Picker("Device", selection: Binding(
                get: { camera.settings.webcam.deviceID ?? camera.webcams.first?.id ?? "" },
                set: { camera.selectWebcam($0) }
            )) {
                ForEach(camera.webcams) { Text($0.name).tag($0.id) }
            }
        }
        Picker("Anti-flicker", selection: Binding(
            get: { camera.settings.webcam.powerLineFrequency },
            set: { camera.setPowerLineFrequency($0) }
        )) {
            Text("50 Hz").tag(PowerLineFrequency.hz50)
            Text("60 Hz").tag(PowerLineFrequency.hz60)
            Text("Off").tag(PowerLineFrequency.off)
        }
        .pickerStyle(.segmented)
        .help("Match your mains frequency so lights don't flicker in the picture (50 Hz in India/Europe).")
        LabeledContent("Camera reports") {
            Text(antiFlickerText).foregroundStyle(antiFlickerOK ? Color.secondary : Color.orange)
        }
    }

    private var antiFlickerOK: Bool {
        if case .applied(let req, let back) = camera.antiFlicker { return req == back }
        return true
    }

    private var antiFlickerText: String {
        switch camera.antiFlicker {
        case .unknown: "—"
        case .notApplicable: "not a USB camera"
        case .unsupported(let why): why
        case .applied(let req, let back): req == back ? back.label : "\(back.label) (asked for \(req.label))"
        case .failed(let why): "failed: \(why)"
        }
    }
}

/// Latest snapshot + count, opens the Library window (⌘L).
struct SnapshotsSummarySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let lib = model.library
        Section("Library") {
            if let s = lib.snapshots.first {
                HStack(spacing: 8) {
                    FileImage(url: lib.cropURL(s), maxPixels: 160)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Last: \(s.zoneName)").font(.callout)
                        Text(s.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text(lib.isLoaded ? "\(lib.snapshots.count) saved" : "Loading…").foregroundStyle(.secondary)
                Spacer()
                OpenLibraryButton(title: "Open Library")
            }
        }
    }
}
