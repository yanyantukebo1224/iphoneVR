import Foundation
import ARKit
import Vision
import Combine
import UIKit
import AVFoundation
import ImageIO
import simd

/// Rear-camera hand tracking. Vision supplies 2D joints; depth is estimated from
/// apparent hand scale because this device class does not provide a LiDAR depth map.
final class ARHandTrackerManager: NSObject, ARSessionDelegate, ObservableObject {
    let session = ARSession()
    private let handPoseRequest = VNDetectHumanHandPoseRequest()
    private let processingQueue = DispatchQueue(label: "com.iphonevr.vision.processing", qos: .userInteractive)
    private let processingStateLock = NSLock()
    private var isProcessingHandFrame = false
    private let smoothingLock = NSLock()
    private var smoothedJoints: [[SIMD3<Float>]?] = [nil, nil]
    private var pinchStates: [Bool] = [false, false]
    private let smoothingFactor: Float = 0.42

    @Published var headPosition: SIMD3<Float> = .zero
    @Published var headRotation: simd_quatf = simd_quatf(real: 1, imag: .zero)
    @Published var leftHandData: HandPacketData?
    @Published var rightHandData: HandPacketData?
    @Published private(set) var trackingStatus: String = "Not started"
    @Published private(set) var detectedHandCount: Int = 0
    private var visionImageOrientation: CGImagePropertyOrientation = .up

    var onTrackingDataUpdated: ((SIMD3<Float>, simd_quatf, HandPacketData?, HandPacketData?) -> Void)?

    override init() {
        super.init()
        handPoseRequest.maximumHandCount = 2
        session.delegate = self
    }

    func startTracking() {
        guard ARWorldTrackingConfiguration.isSupported else {
            DispatchQueue.main.async { self.trackingStatus = "ARKit world tracking unsupported" }
            return
        }

        let runSession: () -> Void = { [weak self] in
            guard let self else { return }
            let configuration = ARWorldTrackingConfiguration()
            configuration.worldAlignment = .gravity
            self.visionImageOrientation = Self.imageOrientationForCurrentInterface()
            self.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
            DispatchQueue.main.async { self.trackingStatus = "Camera running; searching for hands" }
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            runSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    guard granted else {
                        self.trackingStatus = "Camera permission denied"
                        return
                    }
                    runSession()
                }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { self.trackingStatus = "Camera permission denied — enable it in Settings" }
        @unknown default:
            DispatchQueue.main.async { self.trackingStatus = "Unknown camera authorization state" }
        }
    }

    private static func imageOrientationForCurrentInterface() -> CGImagePropertyOrientation {
        let orientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.interfaceOrientation ?? .landscapeRight
        // ARFrame.capturedImage is in camera sensor orientation. Convert it to
        // the current landscape interface orientation before Vision inference.
        switch orientation {
        case .landscapeLeft: return .up
        case .landscapeRight: return .down
        case .portrait: return .right
        case .portraitUpsideDown: return .left
        default: return .up
        }
    }

    private func publishTrackingLost() {
        onTrackingDataUpdated?(headPosition, headRotation, nil, nil)
    }

    func stopTracking() {
        session.pause()
        publishTrackingLost()
        DispatchQueue.main.async {
            self.trackingStatus = "Stopped"
            self.detectedHandCount = 0
            self.leftHandData = nil
            self.rightHandData = nil
        }
        smoothingLock.lock()
        smoothedJoints = [nil, nil]
        pinchStates = [false, false]
        smoothingLock.unlock()
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        publishTrackingLost()
        DispatchQueue.main.async {
            self.trackingStatus = "ARKit error: \(error.localizedDescription)"
        }
    }

    func sessionWasInterrupted(_ session: ARSession) {
        publishTrackingLost()
        DispatchQueue.main.async { self.trackingStatus = "Camera interrupted" }
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { self.trackingStatus = "Camera resumed; searching for hands" }
        startTracking()
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let transform = frame.camera.transform
        let position = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        let rotation = simd_normalize(simd_quaternion(transform))

        DispatchQueue.main.async {
            self.headPosition = position
            self.headRotation = rotation
        }

        // Keep latency bounded: process the newest available frame only.
        processingStateLock.lock()
        let shouldProcess = !isProcessingHandFrame
        if shouldProcess { isProcessingHandFrame = true }
        processingStateLock.unlock()
        guard shouldProcess else { return }

        let pixelBuffer = frame.capturedImage
        let timestamp = frame.timestamp
        processingQueue.async {
            defer {
                self.processingStateLock.lock()
                self.isProcessingHandFrame = false
                self.processingStateLock.unlock()
            }

            let handler = VNImageRequestHandler(
                cvPixelBuffer: pixelBuffer,
                orientation: self.visionImageOrientation,
                options: [:]
            )
            do {
                try handler.perform([self.handPoseRequest])
                self.processHandObservation(
                    results: self.handPoseRequest.results,
                    headPosition: position,
                    headRotation: rotation,
                    timestamp: timestamp
                )
            } catch {
                print("Vision Hand Error: \(error)")
                self.onTrackingDataUpdated?(position, rotation, nil, nil)
            }
        }
    }

    private func processHandObservation(
        results: [VNHumanHandPoseObservation]?,
        headPosition: SIMD3<Float>,
        headRotation: simd_quatf,
        timestamp: TimeInterval
    ) {
        var newLeft: HandPacketData?
        var newRight: HandPacketData?

        let observations = results ?? []
        for observation in observations {
            let side: UInt32 = observation.chirality == .left ? 0 : 1
            guard let hand = buildHandData(from: observation, chirality: side) else { continue }
            if side == 0 { newLeft = hand } else { newRight = hand }
        }

        let gcMgr = GameControllerManager.shared
        let leftInput = gcMgr.getInputData(for: 0)
        let rightInput = gcMgr.getInputData(for: 1)

        if leftInput.isConnected == 1 {
            if newLeft == nil { newLeft = createBaseHandData(chirality: 0) }
            newLeft?.controller = leftInput
        }
        if rightInput.isConnected == 1 {
            if newRight == nil { newRight = createBaseHandData(chirality: 1) }
            newRight?.controller = rightInput
        }

        let validHandCount = (newLeft?.isTracked == 1 ? 1 : 0) + (newRight?.isTracked == 1 ? 1 : 0)
        DispatchQueue.main.async {
            self.leftHandData = newLeft
            self.rightHandData = newRight
            self.detectedHandCount = validHandCount
            self.trackingStatus = validHandCount == 0
                ? "Camera running; no hands detected"
                : "Tracking \(validHandCount) hand(s)"
        }
        onTrackingDataUpdated?(headPosition, headRotation, newLeft, newRight)
    }

    private var jointNames: [VNHumanHandPoseObservation.JointName] {
        [
            .wrist,
            .thumbCMC, .thumbMP, .thumbIP, .thumbTip,
            .indexMCP, .indexPIP, .indexDIP, .indexTip,
            .middleMCP, .middlePIP, .middleDIP, .middleTip,
            .ringMCP, .ringPIP, .ringDIP, .ringTip,
            .littleMCP, .littlePIP, .littleDIP, .littleTip
        ]
    }

    private func buildHandData(
        from observation: VNHumanHandPoseObservation,
        chirality: UInt32
    ) -> HandPacketData? {
        guard let points = try? observation.recognizedPoints(.all),
              let wrist = points[.wrist],
              wrist.confidence >= 0.35 else { return nil }

        let names = jointNames
        var normalized = [SIMD2<Float>](repeating: .zero, count: 21)
        var valid = [Bool](repeating: false, count: 21)
        for (index, name) in names.enumerated() {
            guard let point = points[name], point.confidence >= 0.25 else { continue }
            normalized[index] = SIMD2<Float>(Float(point.location.x), Float(point.location.y))
            valid[index] = true
        }
        guard valid[0] else { return nil }

        // Estimate camera-space depth from apparent palm width. Clamp aggressively
        // to prevent a single poor detection from teleporting the virtual hand.
        let palmWidth = valid[5] && valid[17]
            ? simd_distance(normalized[5], normalized[17])
            : 0.18
        let estimatedDepth = min(0.85, max(0.22, 0.105 / max(0.08, palmWidth)))
        let wristPoint = normalized[0]
        let wristPosition = SIMD3<Float>(
            (wristPoint.x - 0.5) * estimatedDepth * 1.65,
            (wristPoint.y - 0.5) * estimatedDepth * 1.65,
            -estimatedDepth
        )

        var positions = [SIMD3<Float>](repeating: wristPosition, count: 21)
        for index in 0..<21 where valid[index] {
            let delta = normalized[index] - wristPoint
            positions[index] = wristPosition + SIMD3<Float>(
                delta.x * estimatedDepth * 1.65,
                delta.y * estimatedDepth * 1.65,
                0
            )
        }

        // Smooth joint positions independently per hand to reduce Vision jitter.
        let sideIndex = Int(chirality)
        smoothingLock.lock()
        if let previous = smoothedJoints[sideIndex], previous.count == positions.count {
            for index in positions.indices {
                positions[index] = previous[index] + (positions[index] - previous[index]) * smoothingFactor
            }
        }
        smoothedJoints[sideIndex] = positions
        smoothingLock.unlock()

        // Keep landmark positions as the primary skeleton representation. The PC
        // driver derives wrist orientation and the 31-bone SteamVR skeleton from
        // these 21 measured landmarks; the per-landmark quaternion is identity by
        // protocol design and must not be mistaken for measured joint rotation.
        let identity = Quaternionf(w: 1, x: 0, y: 0, z: 0)
        let bones = positions.map { point in
            BoneTransform(
                position: Vector3f(x: point.x, y: point.y, z: point.z),
                orientation: identity
            )
        }
        let tupleJoints: HandJointsTuple = (
            bones[0], bones[1], bones[2], bones[3], bones[4],
            bones[5], bones[6], bones[7], bones[8], bones[9],
            bones[10], bones[11], bones[12], bones[13], bones[14],
            bones[15], bones[16], bones[17], bones[18], bones[19], bones[20]
        )

        func curl(_ mcp: Int, _ pip: Int, _ tip: Int) -> Float {
            guard valid[mcp], valid[pip], valid[tip] else { return 0 }
            let first = positions[mcp] - positions[pip]
            let second = positions[tip] - positions[pip]
            let firstLength = simd_length(first)
            let secondLength = simd_length(second)
            guard firstLength > 0.0001, secondLength > 0.0001 else { return 0 }
            let cosine = max(-1, min(1, simd_dot(first / firstLength, second / secondLength)))
            let angle = acos(cosine)
            return max(0, min(1, (Float.pi - angle) / Float.pi))
        }

        // Finger spread is measured at the knuckles relative to the middle-finger
        // axis. This feeds the PC-side skeletal retargeter instead of hard-coded 0s.
        let palmAxis = normalized[9] - normalized[0]
        let palmAxisLength = max(0.0001, simd_length(palmAxis))
        let palmDirection = palmAxis / palmAxisLength
        func splay(_ mcp: Int) -> Float {
            guard valid[mcp], valid[9] else { return 0 }
            let offset = normalized[mcp] - normalized[9]
            let signed = offset.x * palmDirection.y - offset.y * palmDirection.x
            return max(-1, min(1, signed / max(0.08, palmWidth) * 2.2))
        }
        let curls = FingerCurls(
            thumb: curl(1, 2, 4),
            index: curl(5, 6, 8),
            middle: curl(9, 10, 12),
            ring: curl(13, 14, 16),
            pinky: curl(17, 18, 20)
        )

        let thumbTip = normalized[4]
        let indexTip = normalized[8]
        let pinchDistance = valid[4] && valid[8] ? simd_distance(thumbTip, indexTip) : 1
        // Hysteresis prevents rapid pinch on/off flicker around one threshold.
        let sideIndexForPinch = Int(chirality)
        smoothingLock.lock()
        let wasPinching = pinchStates[sideIndexForPinch]
        let pinchThreshold: Float = wasPinching ? 0.075 : 0.050
        let isPinchingNow = valid[4] && valid[8] && pinchDistance < pinchThreshold
        pinchStates[sideIndexForPinch] = isPinchingNow
        smoothingLock.unlock()
        let isPinching: UInt32 = isPinchingNow ? 1 : 0

        return HandPacketData(
            chirality: chirality,
            isTracked: 1,
            isPinching: isPinching,
            pinchDistance: pinchDistance,
            curls: curls,
            splays: FingerSplays(
                thumb: splay(1),
                index: splay(5),
                middle: 0,
                ring: splay(13),
                pinky: splay(17)
            ),
            joints: tupleJoints,
            controller: GameControllerManager.shared.getInputData(for: chirality)
        )
    }

    private func createBaseHandData(chirality: UInt32) -> HandPacketData {
        let isLeft = chirality == 0
        let wrist = BoneTransform(
            position: Vector3f(x: isLeft ? -0.18 : 0.18, y: -0.15, z: -0.45),
            orientation: Quaternionf(w: 1, x: 0, y: 0, z: 0)
        )
        let identity = BoneTransform(
            position: Vector3f(),
            orientation: Quaternionf(w: 1, x: 0, y: 0, z: 0)
        )
        let tupleJoints: HandJointsTuple = (
            wrist, identity, identity, identity, identity,
            identity, identity, identity, identity, identity,
            identity, identity, identity, identity, identity,
            identity, identity, identity, identity, identity, identity
        )
        return HandPacketData(
            chirality: chirality,
            isTracked: 0,
            isPinching: 0,
            pinchDistance: 1,
            curls: FingerCurls(),
            splays: FingerSplays(),
            joints: tupleJoints,
            controller: GameControllerManager.shared.getInputData(for: chirality)
        )
    }
}
