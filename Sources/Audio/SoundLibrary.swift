// SPDX-License-Identifier: GPL-3.0-or-later
@preconcurrency import AVFoundation
import Foundation

/// Every sound a zone can use (PRD §5, §5.1): the bundled tones (`tools/make_sounds`, CC0), the
/// spoken alerts (rendered on this Mac with the system voice at first use, cached in the container,
/// never shipped: Apple's voice licence doesn't allow redistributing them) and the user's imports
/// (copied into the container, so no ongoing file access).
///
/// Ids: `builtin:<file>`, `spoken:<key>`, `imported:<uuid>`.
struct SoundLibrary: Sendable {
    enum Kind: String, Sendable { case builtin, spoken, imported }

    struct Entry: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var kind: Kind
    }

    static let builtins: [(file: String, name: String)] = [
        ("soft-chime", "Soft chime"), ("doorbell", "Two-tone doorbell"), ("triple-beep", "Triple beep"),
        ("urgent-beep", "Urgent beep"), ("siren-sweep", "Siren sweep"), ("bell-ding", "Bell ding"),
        ("gentle-ping", "Gentle ping"),
    ]

    static let spoken: [(key: String, text: String)] = [
        ("person-detected", "Person detected"), ("zone-one", "Zone one"), ("zone-two", "Zone two"),
    ]

    /// Imports longer than this are refused (they would be decoded into memory and loop badly).
    static let maxImportSeconds = 30.0
    static let maxImportBytes = 50 * 1024 * 1024
    static let importTypes = ["wav", "aif", "aiff", "aifc", "mp3", "m4a", "caf"]

    /// `Application Support/NotifyMotion/Sounds/` (imports) and its `Spoken/` subfolder.
    let folder: URL
    let bundle: Bundle

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "NotifyMotion/Sounds", directoryHint: .isDirectory)
    }

    init(folder: URL = SoundLibrary.defaultFolder, bundle: Bundle = .main) {
        self.folder = folder
        self.bundle = bundle
    }

    func entries(imported: [ImportedSound]) -> [Entry] {
        Self.builtins.map { Entry(id: "builtin:\($0.file)", name: $0.name, kind: .builtin) }
            + Self.spoken.map { Entry(id: "spoken:\($0.key)", name: "Spoken: “\($0.text)”", kind: .spoken) }
            + imported.map { Entry(id: "imported:\($0.id.uuidString)", name: $0.name, kind: .imported) }
    }

    static func kind(of id: String) -> Kind? {
        guard let colon = id.firstIndex(of: ":") else { return nil }
        return Kind(rawValue: String(id[..<colon]))
    }

    static func key(of id: String) -> String {
        guard let colon = id.firstIndex(of: ":") else { return id }
        return String(id[id.index(after: colon)...])
    }

    static func importedID(_ sound: ImportedSound) -> String { "imported:\(sound.id.uuidString)" }

    func name(of id: String, imported: [ImportedSound]) -> String? {
        entries(imported: imported).first { $0.id == id }?.name
    }

    /// The file to play, or nil when it doesn't exist (yet: spoken alerts before rendering).
    func url(for id: String, imported: [ImportedSound]) -> URL? {
        let key = Self.key(of: id)
        let url: URL?
        switch Self.kind(of: id) {
        case .builtin:
            url = Self.builtins.contains { $0.file == key } ? bundle.url(forResource: key, withExtension: "caf") : nil
        case .spoken:
            url = Self.spoken.contains { $0.key == key } ? spokenURL(key) : nil
        case .imported:
            url = imported.first { $0.id.uuidString == key }.map { folder.appending(path: $0.fileName) }
        case nil:
            url = nil
        }
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func spokenURL(_ key: String) -> URL { folder.appending(path: "Spoken/\(key).caf") }

    func spokenText(of id: String) -> String? {
        let key = Self.key(of: id)
        return Self.spoken.first { $0.key == key }?.text
    }

    // MARK: - Import

    enum ImportError: LocalizedError, Equatable {
        case unsupportedType(String)
        case tooLarge
        case tooLong(Double)
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedType(let ext): "“.\(ext)” files aren't supported. Use WAV, AIFF, MP3, M4A or CAF."
            case .tooLarge: "The file is larger than 50 MB."
            case .tooLong(let s): "The sound is \(Int(s.rounded())) s long; the limit is \(Int(SoundLibrary.maxImportSeconds)) s."
            case .unreadable(let why): "The file can't be played: \(why)"
            }
        }
    }

    /// Checks `source` decodes, then copies it into the container under a new name.
    func importSound(from source: URL) throws -> ImportedSound {
        let ext = source.pathExtension.lowercased()
        guard Self.importTypes.contains(ext) else { throw ImportError.unsupportedType(ext) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.maxImportBytes else { throw ImportError.tooLarge }
        let duration: Double
        do {
            let file = try AVAudioFile(forReading: source)
            guard file.length > 0, file.fileFormat.sampleRate > 0 else { throw ImportError.unreadable("it is empty") }
            duration = Double(file.length) / file.fileFormat.sampleRate
        } catch let e as ImportError {
            throw e
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }
        guard duration <= Self.maxImportSeconds else { throw ImportError.tooLong(duration) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID()
        let fileName = "\(id.uuidString).\(ext)"
        try FileManager.default.copyItem(at: source, to: folder.appending(path: fileName))
        let name = source.deletingPathExtension().lastPathComponent
        return ImportedSound(id: id, name: name.isEmpty ? "Imported sound" : name, fileName: fileName, duration: duration)
    }

    func deleteFile(of sound: ImportedSound) {
        try? FileManager.default.removeItem(at: folder.appending(path: sound.fileName))
    }
}

/// Renders a spoken alert with the system voice into a CAF file (no runtime speech while alarming,
/// and the result plays through the same engine/device as every other sound). Output only.
@MainActor
enum SpeechRenderer {
    enum RenderError: LocalizedError {
        case noAudio
        var errorDescription: String? { "The system voice produced no audio." }
    }

    private final class Job: @unchecked Sendable {
        let synth = AVSpeechSynthesizer()
        var file: AVAudioFile?
        var error: (any Error)?
        var frames: AVAudioFramePosition = 0
        var done = false
    }

    static func render(_ text: String, to url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).caf")
        let utterance = AVSpeechUtterance(string: text)
        // the texts are English: the user's English variant if they use one, else US English
        let current = AVSpeechSynthesisVoice.currentLanguageCode()
        utterance.voice = AVSpeechSynthesisVoice(language: current.hasPrefix("en") ? current : "en-US")
        let job = Job()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            job.synth.write(utterance) { buffer in
                guard !job.done else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    // a zero-length buffer marks the end
                    job.done = true
                    job.file = nil // closes the file
                    if let e = job.error { cont.resume(throwing: e) }
                    else if job.frames == 0 { cont.resume(throwing: RenderError.noAudio) }
                    else { cont.resume() }
                    return
                }
                do {
                    if job.file == nil {
                        job.file = try AVAudioFile(forWriting: tmp, settings: pcm.format.settings,
                                                   commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try job.file?.write(from: pcm)
                    job.frames += AVAudioFramePosition(pcm.frameLength)
                } catch {
                    job.error = error
                }
            }
        }
        _ = job.synth // keep the synthesiser alive until the end
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
