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
        let deliver = { [weak self] in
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
