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

    private let textureLock = NSLock()
    private var currentTexture: MTLTexture?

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

        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, defaultDevice, nil, &textureCache)
    }

    private func setupPipeline() {
        guard let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "vrVertexShader"),
              let fragment = library.makeFunction(name: "vrDistortionFragmentShader") else {
            print("Failed to load VR Metal shader functions")
            return
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = mtkView.colorPixelFormat

        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            print("Failed to create VR render pipeline: \(error)")
        }
    }

    /// Entry point reserved for a future VideoToolbox/Moonlight decoder output.
    func processDecodedFrame(pixelBuffer: CVPixelBuffer) {
        guard let cache = textureCache else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let metalFormat: MTLPixelFormat

        switch pixelFormat {
        case kCVPixelFormatType_32BGRA:
            metalFormat = .bgra8Unorm
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            // The current fragment shader expects one RGB texture. NV12 needs a
            // dedicated two-plane YCbCr shader and is deliberately not misread as BGRA.
            return
        default:
            return
        }

        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            metalFormat, width, height, 0, &cvTexture
        )

        guard status == kCVReturnSuccess,
              let texture = cvTexture.flatMap(CVMetalTextureGetTexture) else { return }

        textureLock.lock()
        currentTexture = texture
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
        textureLock.unlock()

        encoder.setRenderPipelineState(pipeline)
        if let texture {
            encoder.setFragmentTexture(texture, index: 0)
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
            textureLock.unlock()
        } catch {
            print("MJPEG texture upload failed: \(error)")
        }
    }
}
