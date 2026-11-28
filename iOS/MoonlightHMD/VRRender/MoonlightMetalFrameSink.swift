import CoreMedia
import CoreVideo
import Foundation

/// Adapter between Moonlight's decoded-frame callback and the HMD Metal renderer.
/// The callback may arrive off-main; the renderer's texture state is updated on main.
final class MoonlightMetalFrameSink {
    weak var renderer: MoonlightVRViewController?

    init(renderer: MoonlightVRViewController) {
        self.renderer = renderer
    }

    func consume(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        // The Moonlight callback's pixel buffer is only guaranteed valid during
        // the callback. Retain it across an asynchronous hop to the main queue.
        CVPixelBufferRetain(pixelBuffer)
        let deliver = { [weak self] in
            defer { CVPixelBufferRelease(pixelBuffer) }
            guard let self, let renderer = self.renderer else { return }
            renderer.processDecodedFrame(pixelBuffer: pixelBuffer)
        }

        if Thread.isMainThread {
            deliver()
        } else {
            DispatchQueue.main.async(execute: deliver)
        }
    }
}
