import UIKit
import Metal
import MetalKit
import CoreVideo
import ImageIO

/// Temporary continuous MJPEG transport used to validate the PC -> iPhone
/// display path. This is not the final low-latency Moonlight transport.
final class MoonlightVRViewController: UIViewController, MTKViewDelegate, URLSessionDataDelegate {
    private var mtkView: MTKView!
    private var device: MTLDevice!
    private var commandQueue: MTLCommandQueue!
    private var pipelineState: MTLRenderPipelineState!
    private var textureCache: CVMetalTextureCache?
    private var textureLoader: MTKTextureLoader!
    private var stereoSourceWarningLabel: UILabel!
    private var lastStereoSourceIsValid: Bool?

    private let textureLock = NSLock()
    private var currentTexture: MTLTexture?
    private var currentChromaTexture: MTLTexture?
    // Keep CVMetalTexture wrappers alive for as long as their Metal textures are used.
    private var currentLumaCVTexture: CVMetalTexture?
    private var currentChromaCVTexture: CVMetalTexture?
    private var currentFrameIsFullRange = false
    private var nv12PipelineState: MTLRenderPipelineState?

    private var streamSession: URLSession?
    private var streamTask: URLSessionDataTask?
    private var receiveBuffer = Data()
    private let maxJPEGFrameSize = 16 * 1024 * 1024
    private let streamQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.iphonevr.mjpeg.receive"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()

    var hostIP: String = "192.168.0.13"

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupMetal()
        setupPipeline()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        mtkView?.frame = view.bounds
    }

    private func setupMetal() {
        guard let defaultDevice = MTLCreateSystemDefaultDevice(),
              let queue = defaultDevice.makeCommandQueue() else {
            assertionFailure("Metal is not supported on this device.")
            return
        }

        device = defaultDevice
        commandQueue = queue
        textureLoader = MTKTextureLoader(device: defaultDevice)

        let view = MTKView(frame: self.view.bounds, device: defaultDevice)
        view.delegate = self
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView = view
        self.view.addSubview(view)

        let warning = UILabel()
        warning.translatesAutoresizingMaskIntoConstraints = false
        warning.text = "MONOSCOPIC SOURCE\nA real SBS left/right stream is required for VR."
        warning.textAlignment = .center
        warning.numberOfLines = 0
        warning.textColor = .white
        warning.font = .systemFont(ofSize: 15, weight: .semibold)
        warning.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        warning.layer.cornerRadius = 12
        warning.layer.masksToBounds = true
        warning.isHidden = true
        self.view.addSubview(warning)
        NSLayoutConstraint.activate([
            warning.centerXAnchor.constraint(equalTo: self.view.centerXAnchor),
            warning.centerYAnchor.constraint(equalTo: self.view.centerYAnchor),
            warning.widthAnchor.constraint(lessThanOrEqualTo: self.view.widthAnchor, multiplier: 0.82),
            warning.leadingAnchor.constraint(greaterThanOrEqualTo: self.view.leadingAnchor, constant: 24),
            warning.trailingAnchor.constraint(lessThanOrEqualTo: self.view.trailingAnchor, constant: -24)
        ])
        warning.layoutMargins = UIEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        stereoSourceWarningLabel = warning

        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, defaultDevice, nil, &textureCache)
    }

    private func setupPipeline() {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "vrVertexShader"),
              let fragment = library.makeFunction(name: "vrDistortionFragmentShader"),
              let nv12Fragment = library.makeFunction(name: "vrDistortionNV12FragmentShader") else {
            print("Failed to load VR Metal shader functions")
            return
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat

        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)

            let nv12Descriptor = MTLRenderPipelineDescriptor()
            nv12Descriptor.vertexFunction = vertex
            nv12Descriptor.fragmentFunction = nv12Fragment
            nv12Descriptor.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat
            nv12PipelineState = try device.makeRenderPipelineState(descriptor: nv12Descriptor)
        } catch {
            print("Failed to create VR render pipeline: \(error)")
        }
    }

    /// Entry point reserved for a future VideoToolbox/Moonlight decoder output.
    func processDecodedFrame(pixelBuffer: CVPixelBuffer) {
        guard let cache = textureCache else { return }

        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)

        if pixelFormat == kCVPixelFormatType_32BGRA {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            var cvTexture: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .bgra8Unorm, width, height, 0, &cvTexture
            )
            guard status == kCVReturnSuccess,
                  let texture = cvTexture.flatMap(CVMetalTextureGetTexture) else { return }

            textureLock.lock()
            currentTexture = texture
            currentChromaTexture = nil
            currentLumaCVTexture = cvTexture
            currentChromaCVTexture = nil
            currentFrameIsFullRange = false
            textureLock.unlock()
            return
        }

        let isFullRange: Bool
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            isFullRange = false
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            isFullRange = true
        default:
            return
        }

        guard CVPixelBufferGetPlaneCount(pixelBuffer) == 2 else { return }
        let lumaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let lumaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        var lumaCVTexture: CVMetalTexture?
        var chromaCVTexture: CVMetalTexture?
        let lumaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .r8Unorm, lumaWidth, lumaHeight, 0, &lumaCVTexture
        )
        let chromaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .rg8Unorm, chromaWidth, chromaHeight, 1, &chromaCVTexture
        )

        guard lumaStatus == kCVReturnSuccess,
              chromaStatus == kCVReturnSuccess,
              let lumaTexture = lumaCVTexture.flatMap(CVMetalTextureGetTexture),
              let chromaTexture = chromaCVTexture.flatMap(CVMetalTextureGetTexture) else { return }

        textureLock.lock()
        currentTexture = lumaTexture
        currentChromaTexture = chromaTexture
        currentLumaCVTexture = lumaCVTexture
        currentChromaCVTexture = chromaCVTexture
        currentFrameIsFullRange = isFullRange
        textureLock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let pipeline = pipelineState,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        textureLock.lock()
        let texture = currentTexture
        let chromaTexture = currentChromaTexture
        let isFullRange = currentFrameIsFullRange
        textureLock.unlock()

        let isStereoPair = texture.map { Float($0.width) / max(Float($0.height), 1) >= 1.9 } ?? false
        if lastStereoSourceIsValid != isStereoPair {
            lastStereoSourceIsValid = isStereoPair
            DispatchQueue.main.async { [weak self] in
                self?.stereoSourceWarningLabel.isHidden = isStereoPair
            }
        }

        if let chromaTexture, let nv12PipelineState {
            var fullRangeFlag: UInt32 = isFullRange ? 1 : 0
            encoder.setRenderPipelineState(nv12PipelineState)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentTexture(chromaTexture, index: 1)
            encoder.setFragmentBytes(&fullRangeFlag, length: MemoryLayout<UInt32>.size, index: 0)
        } else {
            encoder.setRenderPipelineState(pipeline)
            if let texture {
                encoder.setFragmentTexture(texture, index: 0)
            }
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startDirectDesktopStream()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDirectDesktopStream()
    }

    /// Uses one persistent HTTP response instead of polling /screen.jpg at 60 Hz.
    /// The PC server currently emits an MJPEG multipart response on this route.
    func startDirectDesktopStream() {
        guard streamTask == nil,
              let url = URL(string: "http://\(hostIP):9051/stream.mjpg") else { return }

        receiveBuffer.removeAll(keepingCapacity: true)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 0
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 1

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: streamQueue)
        streamSession = session

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 0
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let task = session.dataTask(with: request)
        streamTask = task
        task.resume()
        print("Connecting to persistent MJPEG stream: \(url)")
    }

    func stopDirectDesktopStream() {
        streamTask?.cancel()
        streamTask = nil
        streamSession?.invalidateAndCancel()
        streamSession = nil
        receiveBuffer.removeAll(keepingCapacity: false)
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            completionHandler(.allow)
        } else {
            print("MJPEG server returned an unexpected HTTP response: \(response)")
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        receiveBuffer.append(data)
        extractJPEGFrames()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, (error as NSError).code != NSURLErrorCancelled {
            print("MJPEG stream disconnected: \(error.localizedDescription)")
        }
        if streamTask === task {
            streamTask = nil
        }
    }

    /// Extract complete JPEG images from the multipart byte stream. Multipart
    /// boundaries and HTTP chunking are intentionally ignored; JPEG SOI/EOI
    /// markers delimit the image payload itself.
    private func extractJPEGFrames() {
        let soi = Data([0xFF, 0xD8])
        let eoi = Data([0xFF, 0xD9])

        while true {
            guard let start = receiveBuffer.range(of: soi) else {
                // Keep a trailing 0xFF in case the marker is split across callbacks.
                let keepLastByte = receiveBuffer.last == 0xFF
                receiveBuffer = keepLastByte ? Data([0xFF]) : Data()
                return
            }

            if start.lowerBound > receiveBuffer.startIndex {
                receiveBuffer.removeSubrange(receiveBuffer.startIndex..<start.lowerBound)
            }

            guard let end = receiveBuffer.range(of: eoi, options: [], in: start.lowerBound..<receiveBuffer.endIndex) else {
                if receiveBuffer.count > maxJPEGFrameSize {
                    print("Dropping oversized/incomplete MJPEG frame")
                    receiveBuffer.removeAll(keepingCapacity: true)
                }
                return
            }

            let frameEnd = end.upperBound
            let jpeg = Data(receiveBuffer[..<frameEnd])
            receiveBuffer.removeSubrange(..<frameEnd)
            decodeJPEGFrame(jpeg)
        }
    }

    private func decodeJPEGFrame(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCache: true
              ] as CFDictionary) else { return }

        do {
            let texture = try textureLoader.newTexture(
                cgImage: image,
                options: [
                    .SRGB: false,
                    .generateMipmaps: false,
                    .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue)
                ]
            )

            textureLock.lock()
            currentTexture = texture
            currentChromaTexture = nil
            currentLumaCVTexture = nil
            currentChromaCVTexture = nil
            currentFrameIsFullRange = false
            textureLock.unlock()
        } catch {
            print("MJPEG texture upload failed: \(error)")
        }
    }
}
