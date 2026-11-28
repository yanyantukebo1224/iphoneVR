import Foundation
import Combine

enum HandGestureType {
    case none
    case pinchStart
    case pinching
    case pinchRelease
    case pointing
}

/// Converts continuous hand measurements into stable interaction states.
final class HandGestureProcessor: ObservableObject {
    @Published private(set) var leftGesture: HandGestureType = .none
    @Published private(set) var rightGesture: HandGestureType = .none

    private var wasLeftPinching = false
    private var wasRightPinching = false
    private var leftPointingFrames = 0
    private var rightPointingFrames = 0

    func processHandState(leftHand: HandPacketData?, rightHand: HandPacketData?) {
        leftGesture = updateGestureState(
            hand: leftHand,
            wasPinching: &wasLeftPinching,
            pointingFrames: &leftPointingFrames
        )
        rightGesture = updateGestureState(
            hand: rightHand,
            wasPinching: &wasRightPinching,
            pointingFrames: &rightPointingFrames
        )
    }

    private func updateGestureState(
        hand: HandPacketData?,
        wasPinching: inout Bool,
        pointingFrames: inout Int
    ) -> HandGestureType {
        guard let hand, hand.isTracked == 1 else {
            wasPinching = false
            pointingFrames = 0
            return .none
        }

        let isPinchingNow = hand.isPinching == 1
        if isPinchingNow && !wasPinching {
            wasPinching = true
            pointingFrames = 0
            return .pinchStart
        }
        if isPinchingNow {
            return .pinching
        }
        if wasPinching {
            wasPinching = false
            return .pinchRelease
        }

        // Require several consecutive frames to avoid flickering on a single
        // noisy curl estimate. Index is extended while the other fingers curl.
        let curls = hand.curls
        let looksLikePoint = curls.index < 0.28 &&
            curls.middle > 0.48 &&
            curls.ring > 0.48 &&
            curls.pinky > 0.42
        pointingFrames = looksLikePoint ? min(pointingFrames + 1, 8) : 0
        return pointingFrames >= 3 ? .pointing : .none
    }
}
