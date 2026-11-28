import CoreMedia
import CoreVideo
import Foundation

/// Bridges Moonlight's decoded-frame callback to the HMD Metal renderer.
/// Swift ARC keeps the CVPixelBuffer alive while the main-queue closure captures it.
final class MoonlightMetalFrameSink {
    weak var renderer: MoonlightVRViewController?

    init(renderer: MoonlightVRViewController) {
        self.renderer = renderer
    }

    func consume(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        let deliver = { [weak self, pixelBuffer] in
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
