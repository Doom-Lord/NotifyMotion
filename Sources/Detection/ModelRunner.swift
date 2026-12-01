// SPDX-License-Identifier: GPL-3.0-or-later
import CoreML
import CoreVideo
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
    case notLoaded
    case unexpectedOutput(String)

    var errorDescription: String? {
        switch self {
        case .missingResource(let name): "Bundled resource not found: \(name)"
        case .unexpectedDescription(let what): "Unexpected model description: \(what)"
        case .notLoaded: "The model is not loaded"
        case .unexpectedOutput(let what): "Unexpected model output: \(what)"
        }
    }
}

/// Owns the bundled YOLOv9 Core ML model and runs it off the main actor:
/// frame → letterbox (vImage, pooled buffers) → Core ML (`.all`: ANE/GPU/CPU) → YOLO decode + NMS.
/// One inference at a time: the actor runs on its own serial dispatch queue and `detect` never
/// suspends, so concurrent callers wait their turn (the pipeline never queues more than one), and the
/// synchronous Core ML prediction blocks that queue, never a Swift-concurrency cooperative thread.
actor ModelRunner {
    static let modelResourceName = "yolov9-s"
    static let labelsResourceName = "coco80"

    private let queue = DispatchSerialQueue(label: "com.doomlord.NotifyMotion.model", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private(set) var model: MLModel?
    private(set) var info: ModelInfo?
    private(set) var labels: [String] = []
    private var letterboxer: Letterboxer?
    /// Rebuilt by `load` for the model's class count (the labels file).
    private var postprocessor = YOLOPostprocessor()
    private var outputBacking: (array: MLMultiArray, buffer: CVPixelBuffer)?

    /// Loads the compiled model (`.mlmodelc`, compiled by Xcode from the `.mlpackage`) and labels from `bundle`.
    @discardableResult
    func load(from bundle: Bundle = .main, computeUnits: MLComputeUnits = .all) async throws -> ModelInfo {
        guard let modelURL = bundle.url(forResource: Self.modelResourceName, withExtension: "mlmodelc") else {
            throw ModelError.missingResource("\(Self.modelResourceName).mlmodelc")
        }
        guard let labelsURL = bundle.url(forResource: Self.labelsResourceName, withExtension: "txt") else {
            throw ModelError.missingResource("\(Self.labelsResourceName).txt")
        }
        return try await load(compiledModel: modelURL, labels: labelsURL, computeUnits: computeUnits)
    }

    /// Loads a compiled model (`.mlmodelc`) and a labels file from anywhere (tools/replay).
    @discardableResult
    func load(compiledModel modelURL: URL, labels labelsURL: URL, computeUnits: MLComputeUnits = .all) async throws -> ModelInfo {
        let start = ContinuousClock.now
        labels = Self.parseLabels(try String(contentsOf: labelsURL, encoding: .utf8))

        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        let model = try await MLModel.load(contentsOf: modelURL, configuration: config)
        let info = try Self.describe(
            model.modelDescription,
            name: Self.modelResourceName,
            computeUnits: computeUnits,
            labelCount: labels.count,
            loadSeconds: (ContinuousClock.now - start).seconds
        )
        guard info.inputWidth == info.inputHeight, info.outputShape.count == 3, info.outputShape[0] == 1,
              info.outputShape[1] == 4 + labels.count else {
            throw ModelError.unexpectedDescription("input \(info.inputWidth)x\(info.inputHeight), output \(info.outputShape)")
        }
        self.model = model
        self.info = info
        letterboxer = try Letterboxer(inputSize: info.inputWidth)
        postprocessor = YOLOPostprocessor(numClasses: labels.count)
        // The backing is FP16; a float32 model lets Core ML allocate its own output.
        let outputType = model.modelDescription.outputDescriptionsByName[info.outputName]?.multiArrayConstraint?.dataType
        outputBacking = outputType == .float16 ? Self.makeOutputBacking(rows: info.outputShape[1], anchors: info.outputShape[2]) : nil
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

    // MARK: - Inference

    /// Runs the model on one frame. `crop` (frame pixels) letterboxes only that region; boxes are
    /// still returned in normalised **full-frame** coordinates. `keepClasses` overrides the postprocess's
    /// classes for this call (second looks: `DetectionClass.secondLookKept`).
    func detect(_ frame: Frame, crop: CGRect? = nil, keepClasses: Set<Int>? = nil) throws -> DetectionResult {
        guard let model, let info, let letterboxer else { throw ModelError.notLoaded }

        let t0 = ContinuousClock.now
        let (input, geometry) = try letterboxer.letterbox(frame.pixelBuffer, crop: crop)
        let t1 = ContinuousClock.now

        let options = MLPredictionOptions()
        if let backing = outputBacking { options.outputBackings = [info.outputName: backing.array] }
        let features = try MLDictionaryFeatureProvider(dictionary: [info.inputName: MLFeatureValue(pixelBuffer: input)])
        let result = try model.prediction(from: features, options: options)
        let t2 = ContinuousClock.now

        guard let output = result.featureValue(for: info.outputName)?.multiArrayValue else {
            throw ModelError.unexpectedOutput("no multi-array named \(info.outputName)")
        }
        let detections = try decode(output, anchors: info.outputShape[2], geometry: geometry, keepClasses: keepClasses)
        let t3 = ContinuousClock.now

        return DetectionResult(
            detections: detections,
            frameWidth: frame.width,
            frameHeight: frame.height,
            frameReceivedAt: frame.receivedAt,
            finishedAt: t3,
            timings: DetectTimings(preprocessMS: (t1 - t0).seconds * 1000,
                                   inferenceMS: (t2 - t1).seconds * 1000,
                                   postprocessMS: (t3 - t2).seconds * 1000)
        )
    }

    private func decode(_ output: MLMultiArray, anchors: Int, geometry: LetterboxGeometry, keepClasses: Set<Int>?) throws -> [Detection] {
        let strides = output.strides.map(\.intValue)
        guard output.shape.map(\.intValue) == [1, 4 + postprocessor.numClasses, anchors], strides.last == 1 else {
            throw ModelError.unexpectedOutput("shape \(output.shape) strides \(strides)")
        }
        let rowStride = strides[1]
        switch output.dataType {
        case .float16:
            return output.withUnsafeBytes { raw in
                postprocessor.detections(raw16: raw.baseAddress!, numAnchors: anchors, rowStride: rowStride, geometry: geometry,
                                         keepClasses: keepClasses)
            }
        case .float32:
            return output.withUnsafeBufferPointer(ofType: Float.self) { buf in
                postprocessor.detections(raw: buf, numAnchors: anchors, rowStride: rowStride, geometry: geometry, keepClasses: keepClasses)
            }
        default:
            throw ModelError.unexpectedOutput("data type \(output.dataType.rawValue)")
        }
    }

    /// An IOSurface-backed FP16 array the model writes into directly (no per-frame output allocation;
    /// the ANE can write to it without a copy). Nil → Core ML allocates the output itself.
    private static func makeOutputBacking(rows: Int, anchors: Int) -> (array: MLMultiArray, buffer: CVPixelBuffer)? {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any]()]
        guard CVPixelBufferCreate(kCFAllocatorDefault, anchors, rows, kCVPixelFormatType_OneComponent16Half,
                                  attrs as CFDictionary, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        let array = MLMultiArray(pixelBuffer: buffer, shape: [1, NSNumber(value: rows), NSNumber(value: anchors)])
        return (array, buffer)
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
