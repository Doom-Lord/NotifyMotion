// SPDX-License-Identifier: GPL-3.0-or-later
import CoreML
import Foundation

/// Facts about the loaded model, safe to pass to the UI.
struct ModelInfo: Sendable, Equatable {
    var name: String
    var inputName: String
    var inputWidth: Int
    var inputHeight: Int
    var outputName: String
    var outputShape: [Int]
    var computeUnits: String
    var availableDevices: [String]
    var labelCount: Int
    var loadSeconds: Double
}

enum ModelError: Error, LocalizedError {
    case missingResource(String)
    case unexpectedDescription(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): "Bundled resource not found: \(name)"
        case .unexpectedDescription(let what): "Unexpected model description: \(what)"
        }
    }
}

/// Owns the bundled YOLOv9 Core ML model. Runs off the main actor.
/// Phase 0: load + describe. Phase 2 adds preprocessing and inference.
actor ModelRunner {
    static let modelResourceName = "yolov9-s"
    static let labelsResourceName = "coco80"

    private(set) var model: MLModel?
    private(set) var labels: [String] = []

    /// Loads the compiled model (`.mlmodelc`, compiled by Xcode from the `.mlpackage`) and labels from `bundle`.
    @discardableResult
    func load(from bundle: Bundle = .main, computeUnits: MLComputeUnits = .all) async throws -> ModelInfo {
        let start = ContinuousClock.now
        guard let modelURL = bundle.url(forResource: Self.modelResourceName, withExtension: "mlmodelc") else {
            throw ModelError.missingResource("\(Self.modelResourceName).mlmodelc")
        }
        labels = try Self.loadLabels(from: bundle)

        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let model = try await MLModel.load(contentsOf: modelURL, configuration: config)
        self.model = model

        let info = try Self.describe(
            model.modelDescription,
            name: Self.modelResourceName,
            computeUnits: computeUnits,
            labelCount: labels.count,
            loadSeconds: (ContinuousClock.now - start).seconds
        )
        Log.detect.notice("""
            model loaded from bundle: \(info.name, privacy: .public) \
            input=\(info.inputName, privacy: .public) \(info.inputWidth, privacy: .public)x\(info.inputHeight, privacy: .public) \
            output=\(info.outputName, privacy: .public) \(info.outputShape.map(String.init).joined(separator: "x"), privacy: .public) \
            computeUnits=\(info.computeUnits, privacy: .public) \
            devices=\(info.availableDevices.joined(separator: ","), privacy: .public) \
            labels=\(info.labelCount, privacy: .public) \
            loadTime=\(String(format: "%.2f", info.loadSeconds), privacy: .public)s
            """)
        return info
    }

    static func loadLabels(from bundle: Bundle) throws -> [String] {
        guard let url = bundle.url(forResource: labelsResourceName, withExtension: "txt") else {
            throw ModelError.missingResource("\(labelsResourceName).txt")
        }
        return parseLabels(try String(contentsOf: url, encoding: .utf8))
    }

    /// One label per line; blank lines ignored.
    static func parseLabels(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func describe(
        _ description: MLModelDescription,
        name: String,
        computeUnits: MLComputeUnits,
        labelCount: Int,
        loadSeconds: Double
    ) throws -> ModelInfo {
        guard let input = description.inputDescriptionsByName.values.first,
              let image = input.imageConstraint else {
            throw ModelError.unexpectedDescription("expected one image input")
        }
        guard let output = description.outputDescriptionsByName.values.first,
              let array = output.multiArrayConstraint else {
            throw ModelError.unexpectedDescription("expected one multi-array output")
        }
        return ModelInfo(
            name: name,
            inputName: input.name,
            inputWidth: image.pixelsWide,
            inputHeight: image.pixelsHigh,
            outputName: output.name,
            outputShape: array.shape.map(\.intValue),
            computeUnits: computeUnits.displayName,
            availableDevices: MLComputeDevice.allComputeDevices.map(\.displayName),
            labelCount: labelCount,
            loadSeconds: loadSeconds
        )
    }
}

extension MLComputeUnits {
    var displayName: String {
        switch self {
        case .cpuOnly: "cpuOnly"
        case .cpuAndGPU: "cpuAndGPU"
        case .all: "all"
        case .cpuAndNeuralEngine: "cpuAndNeuralEngine"
        @unknown default: "unknown(\(rawValue))"
        }
    }
}

extension MLComputeDevice {
    var displayName: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .neuralEngine: "ANE"
        @unknown default: "other"
        }
    }
}

extension Duration {
    var seconds: Double {
        let c = components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
