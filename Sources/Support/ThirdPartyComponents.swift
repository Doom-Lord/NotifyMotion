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
    ]
}
