import CoreGraphics

/// Guided enrolment: the same six poses and thresholds as the web client, pose formula from /api/pose.
public struct PoseGuide {
    public enum Step: Equatable {
        case noFace, tooSmall
        case adjust(Int)    // step index, pose not reached
        case hold(Int)      // pose reached, keep still
        case capture(Int)   // take this photo now
        case done
    }

    public static let cues = ["Look straight at the camera", "Turn your face left", "Turn your face right",
                              "Tilt up slightly", "Tilt down slightly", "Look straight again"]
    static let yawFront: Float = 0.12, yawTurn: Float = 0.22, pitchDelta: Float = 0.09
    static let holdFrames = 3
    static let minSize: CGFloat = 0.15

    private var index = 0
    private var held = 0
    private var levelPitch: Float = 0.55

    public init() {}

    /// yaw > 0: head turned to the person's own left. Needs an unmirrored image.
    public static func pose(_ face: Face) -> (yaw: Float, pitch: Float) {
        let k = face.kps
        let eyes = CGPoint(x: (k[0].x + k[1].x) / 2, y: (k[0].y + k[1].y) / 2)
        let mouth = CGPoint(x: (k[3].x + k[4].x) / 2, y: (k[3].y + k[4].y) / 2)
        let eyeDistance = max(hypot(k[1].x - k[0].x, k[1].y - k[0].y), 1e-6)
        let drop = max(mouth.y - eyes.y, 1e-6)
        return (Float((k[2].x - eyes.x) / eyeDistance), Float((k[2].y - eyes.y) / drop))
    }

    public mutating func feed(_ face: Face?, imageSize: CGSize) -> Step {
        if index == Self.cues.count { return .done }
        guard let face else { held = 0; return .noFace }
        if face.size / min(imageSize.width, imageSize.height) < Self.minSize { held = 0; return .tooSmall }
        let (yaw, pitch) = Self.pose(face)
        if index == 0 && abs(yaw) < Self.yawFront { levelPitch = pitch }
        guard reached(yaw: yaw, pitch: pitch) else { held = 0; return .adjust(index) }
        held += 1
        if held < Self.holdFrames { return .hold(index) }
        held = 0
        index += 1
        return .capture(index - 1)
    }

    private func reached(yaw: Float, pitch: Float) -> Bool {
        switch index {
        case 1: return yaw > Self.yawTurn && yaw < 0.6
        case 2: return yaw < -Self.yawTurn && yaw > -0.6
        case 3: return abs(yaw) < Self.yawTurn && pitch < levelPitch - Self.pitchDelta
        case 4: return abs(yaw) < Self.yawTurn && pitch > levelPitch + Self.pitchDelta
        default: return abs(yaw) < Self.yawFront && abs(pitch - levelPitch) < Self.pitchDelta * 0.6
        }
    }
}
