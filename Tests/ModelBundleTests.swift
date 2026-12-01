// SPDX-License-Identifier: GPL-3.0-or-later
import CoreML
import Foundation
import Testing
@testable import NotifyMotion

@Suite("Bundled model")
struct ModelBundleTests {
    @Test func labelsAreCoco80() throws {
        let labels = try ModelRunner.loadLabels(from: .main)
        #expect(labels.count == 80)
        #expect(labels[0] == "person")
        #expect(labels[14] == "bird")
    }

    @Test func parseLabelsIgnoresBlankLinesAndWhitespace() {
        #expect(ModelRunner.parseLabels("person\n\n bicycle \r\ncar\n") == ["person", "bicycle", "car"])
    }

    @Test func compiledModelIsInAppBundle() {
        #expect(Bundle.main.url(forResource: ModelRunner.modelResourceName, withExtension: "mlmodelc") != nil)
    }

    @Test func modelLoadsWithExpectedShape() async throws {
        let runner = ModelRunner()
        let info = try await runner.load(from: .main, computeUnits: .cpuOnly)
        #expect(info.inputName == "image")
        #expect(info.inputWidth == 640 && info.inputHeight == 640)
        #expect(info.outputName == "output")
        #expect(info.outputShape == [1, 84, 8400])
        #expect(info.labelCount == 80)
    }

    @Test func fixturesAreBundledWithTests() throws {
        let bundle = Bundle(for: BundleToken.self)
        let url = try #require(bundle.url(forResource: "yolov9-s_expected", withExtension: "json"))
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((json["images"] as? [Any])?.count == 3)
        for name in ["people_pigeons", "pedestrians_portrait", "pigeon_only"] {
            #expect(bundle.url(forResource: name, withExtension: "jpg") != nil)
        }
    }
}

@Suite("Third-party notices")
struct NoticesTests {
    @Test func licenceFilesAreInAppBundle() {
        #expect(Bundle.main.url(forResource: "LICENSE", withExtension: nil) != nil)
        #expect(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") != nil)
    }

    /// What About's disclosure groups show (read when first opened).
    @Test func aboutReadsTheBundledTexts() {
        #expect(AboutView.bundledText("LICENSE", ext: nil).contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(AboutView.bundledText("THIRD_PARTY_NOTICES", ext: "md").contains("FFmpeg"))
        #expect(AboutView.bundledText("NOPE", ext: nil) == "NOPE not found in app bundle.")
    }

    @Test func aboutListsTheModelLicence() {
        #expect(ThirdPartyComponents.all.contains { $0.license == "GPL-3.0" && $0.name.contains("YOLOv9") })
    }

    @Test func ffmpegIsLinkedLGPLAndListed() throws {
        #expect(FFmpegInfo.license.hasPrefix("LGPL"))
        let listed = try #require(ThirdPartyComponents.all.first { $0.name.hasPrefix("FFmpeg") })
        #expect(listed.license == "LGPL-2.1+")
        #expect(listed.name.contains(FFmpegInfo.version))
        let notices = try String(contentsOf: #require(Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")), encoding: .utf8)
        #expect(notices.contains("FFmpeg \(FFmpegInfo.version)"))
    }
}

private final class BundleToken {}
