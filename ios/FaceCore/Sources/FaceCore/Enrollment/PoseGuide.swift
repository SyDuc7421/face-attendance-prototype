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

    /// What the last frame showed, for drawing the progress ring.
    public struct Reading: Equatable {
        public let step: Int
        public let yaw: Float, pitch: Float     // pitch relative to looking straight ahead; > 0 = down
        public let progress: Float              // 0...1 of this step: up to 0.6 nearing the pose, the rest holding it

        public init(step: Int, yaw: Float, pitch: Float, progress: Float) {
            (self.step, self.yaw, self.pitch, self.progress) = (step, yaw, pitch, progress)
        }
    }

    public static let cues = ["Look straight at the camera", "Turn your face left", "Turn your face right",
                              "Tilt up slightly", "Tilt down slightly", "Look straight again"]
    static let yawFront: Float = 0.12, yawTurn: Float = 0.22, pitchDelta: Float = 0.09
    static let holdFrames = 3
    static let minSize: CGFloat = 0.15

    private var index = 0
    private var held = 0
    private var levelPitch: Float = 0.55
    /// nil while no usable face is in the frame.
    public private(set) var reading: Reading?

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
        reading = nil
        guard let face else { held = 0; return .noFace }
        if face.size / min(imageSize.width, imageSize.height) < Self.minSize { held = 0; return .tooSmall }
        let (yaw, pitch) = Self.pose(face)
        if index == 0 && abs(yaw) < Self.yawFront { levelPitch = pitch }
        let isReached = reached(yaw: yaw, pitch: pitch)
        held = isReached ? held + 1 : 0
        let progress = isReached ? 0.6 + 0.4 * Float(held) / Float(Self.holdFrames) : 0.6 * nearness(yaw: yaw, pitch: pitch)
        reading = Reading(step: index, yaw: yaw, pitch: pitch - levelPitch, progress: progress)
        guard isReached else { return .adjust(index) }
        if held < Self.holdFrames { return .hold(index) }
        held = 0
        index += 1
        return .capture(index - 1)
    }

    /// 0...1: how close the head is to this step's pose.
    private func nearness(yaw: Float, pitch: Float) -> Float {
        let tilt = pitch - levelPitch, near: Float
        switch index {
        case 1: near = yaw / Self.yawTurn
        case 2: near = -yaw / Self.yawTurn
        case 3: near = -tilt / Self.pitchDelta
        case 4: near = tilt / Self.pitchDelta
        default: near = 1 - hypot(yaw / (2 * Self.yawFront), tilt / (2 * Self.pitchDelta))
        }
        return min(max(near, 0), 1)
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
