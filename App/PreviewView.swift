// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import CoreMedia
import Synchronization
import SwiftUI

/// Live video, aspect-fit, via AVSampleBufferDisplayLayer (hardware composited, no copies).
struct PreviewView: NSViewRepresentable {
    let hub: FrameHub

    func makeNSView(context: Context) -> PreviewNSView {
        let view = PreviewNSView()
        view.renderer.attach(to: hub)
        return view
    }

    func updateNSView(_ view: PreviewNSView, context: Context) {
        view.renderer.attach(to: hub)
    }

    static func dismantleNSView(_ view: PreviewNSView, coordinator: ()) {
        view.renderer.detach()
    }
}

final class PreviewNSView: NSView {
    let displayLayer = AVSampleBufferDisplayLayer()
    lazy var renderer = PreviewRenderer(layer: displayLayer)

    override init(frame: NSRect) {
        super.init(frame: frame)
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func makeBackingLayer() -> CALayer { displayLayer }
}

/// Moves frames from the hub to the display layer on its own queue, at most 30 fps, dropping
/// frames whenever the previous one is still being enqueued (never queues).
final class PreviewRenderer: @unchecked Sendable {
    static let maxFPS = 30.0

    /// Fetched once on the main actor (the SDK isolates the layer property); the renderer itself
    /// is made to be fed from any queue.
    private nonisolated(unsafe) let videoRenderer: AVSampleBufferVideoRenderer
    private let queue = DispatchQueue(label: "com.doomlord.NotifyMotion.preview", qos: .userInteractive)
    private let busy = Atomic<Bool>(false)
    private let attached = Mutex<(hub: FrameHub, id: FrameHub.ObserverID)?>(nil)
    // queue-only state
    private var lastEnqueue: ContinuousClock.Instant?
    private var format: CMVideoFormatDescription?
    private var formatKey: (width: Int, height: Int, pixelFormat: OSType)?
    private var framesSinceFullCheck = 0

    @MainActor
    init(layer: AVSampleBufferDisplayLayer) {
        videoRenderer = layer.sampleBufferRenderer
    }

    func attach(to hub: FrameHub) {
        let already = attached.withLock { $0?.hub === hub }
        guard !already else { return }
        detach()
        let id = hub.observe { [weak self] frame in self?.submit(frame) }
        attached.withLock { $0 = (hub, id) }
    }

    func detach() {
        if let current = attached.withLock({ a -> (hub: FrameHub, id: FrameHub.ObserverID)? in defer { a = nil }; return a }) {
            current.hub.removeObserver(current.id)
        }
        queue.async { [self] in videoRenderer.flush(removingDisplayedImage: true, completionHandler: nil) }
    }

    private func submit(_ frame: Frame) {
        guard !busy.exchange(true, ordering: .acquiringAndReleasing) else { return }
        queue.async { [self] in
            defer { busy.store(false, ordering: .releasing) }
            let now = ContinuousClock.now
            if let last = lastEnqueue, (now - last).seconds < 1 / Self.maxFPS - 0.004 { return }
            guard let sample = makeSampleBuffer(frame.pixelBuffer) else { return }
            let renderer = videoRenderer
            if renderer.status == .failed {
                Log.capture.error("preview renderer failed: \(renderer.error?.localizedDescription ?? "?", privacy: .public); flushing")
                renderer.flush()
            }
            renderer.enqueue(sample)
            lastEnqueue = now
        }
    }

    private func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        // CMVideoFormatDescriptionMatchesImageBuffer reads the IOSurface attachments through the kernel
        // (~1 % CPU at 25 fps), so compare size + pixel format every frame and do the full check
        // (colour attachments) only about once a second.
        let key = (width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer),
                   pixelFormat: CVPixelBufferGetPixelFormatType(pixelBuffer))
        framesSinceFullCheck += 1
        var stale = format == nil || formatKey.map { $0 != key } ?? true
        if !stale, framesSinceFullCheck >= 30 {
            framesSinceFullCheck = 0
            stale = !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: pixelBuffer)
        }
        if stale {
            var newFormat: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &newFormat)
            format = newFormat
            formatKey = key
            framesSinceFullCheck = 0
        }
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}
