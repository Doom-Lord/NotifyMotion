// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Components shipped in (or baked into) the app. Mirrors THIRD_PARTY_NOTICES.md and
/// is shown in the About window. Keep both in sync.
struct ThirdPartyComponent: Identifiable, Sendable, Hashable {
    var id: String { name }
    let name: String
    let detail: String
    let license: String
    let source: URL
}

enum ThirdPartyComponents {
    static let appLicense = "GPL-3.0-or-later"
    static let sourceCode = URL(string: "https://github.com/Doom-Lord/NotifyMotion")!
    static let readme = URL(string: "https://github.com/Doom-Lord/NotifyMotion#readme")!

    static let all: [ThirdPartyComponent] = [
        ThirdPartyComponent(
            name: "YOLOv9 (yolov9-s weights)",
            detail: "Person detector, converted to Core ML FP16. © Wang, Yeh, Liao.",
            license: "GPL-3.0",
            source: URL(string: "https://github.com/WongKinYiu/yolov9")!
        ),
        ThirdPartyComponent(
            name: "COCO class labels",
            detail: "80 category names (coco80.txt). © COCO Consortium.",
            license: "CC BY 4.0",
            source: URL(string: "https://cocodataset.org")!
        ),
        ThirdPartyComponent(
            name: "FFmpeg 9.1 (libavformat, libavcodec, libavutil)",
            detail: "RTSP demuxing only, minimal static build, sources unmodified. © the FFmpeg developers. Rebuild/relink: Vendor/FFmpeg in the source repo.",
            license: "LGPL-2.1+",
            source: URL(string: "https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz")!
        ),
        ThirdPartyComponent(
            name: "python-kasa (protocol, ported to Swift)",
            detail: "The Tapo hub login, encryption and siren commands in TapoProtocol/TapoHubClient are a Swift port of its SSL-AES transport and smartcam alarm module. No Python code ships. © the python-kasa developers.",
            license: "GPL-3.0",
            source: URL(string: "https://github.com/python-kasa/python-kasa")!
        ),
    ]
}
