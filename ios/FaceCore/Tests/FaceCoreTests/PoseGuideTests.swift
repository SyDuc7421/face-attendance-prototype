import XCTest
@testable import FaceCore

final class PoseGuideTests: XCTestCase {
    let frame = CGSize(width: 480, height: 640)

    /// A face whose nose position gives exactly this yaw and pitch.
    func face(yaw: CGFloat = 0, pitch: CGFloat = 0.55, size: CGFloat = 200) -> Face {
        let kps = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 150 + yaw * 100, y: 100 + pitch * 100),
                   CGPoint(x: 120, y: 200), CGPoint(x: 180, y: 200)]
        return Face(bbox: CGRect(x: 50, y: 50, width: size, height: size), score: 0.9, kps: kps)
    }

    func testPoseFormulaMatchesServer() {
        let pose = PoseGuide.pose(face(yaw: 0.3, pitch: 0.6))
        XCTAssertEqual(pose.yaw, 0.3, accuracy: 0.001)
        XCTAssertEqual(pose.pitch, 0.6, accuracy: 0.001)
    }

    func testEachStepNeedsItsPoseHeld() {
        var guide = PoseGuide()
        XCTAssertEqual(guide.feed(nil, imageSize: frame), .noFace)
        XCTAssertEqual(guide.feed(face(size: 70), imageSize: frame), .tooSmall)     // 70/480 < 0.15
        XCTAssertEqual(guide.feed(face(), imageSize: frame), .hold(0))
        XCTAssertEqual(guide.feed(face(), imageSize: frame), .hold(0))
        XCTAssertEqual(guide.feed(face(), imageSize: frame), .capture(0))

        XCTAssertEqual(guide.feed(face(yaw: -0.3), imageSize: frame), .adjust(1))   // wrong way
        XCTAssertEqual(guide.feed(face(yaw: 0.3), imageSize: frame), .hold(1))
        XCTAssertEqual(guide.feed(face(yaw: 0.3), imageSize: frame), .hold(1))
        XCTAssertEqual(guide.feed(face(yaw: 0.3), imageSize: frame), .capture(1))
    }

    func testReadingFillsAsThePoseGetsCloser() throws {
        var guide = PoseGuide()
        func progress(_ face: Face?) -> Float? {
            _ = guide.feed(face, imageSize: frame)
            return guide.reading?.progress
        }
        XCTAssertNil(progress(nil))
        XCTAssertNil(progress(face(size: 70)))
        for expected: Float in [0.733, 0.867, 1] {      // reached: the rest fills while holding still
            XCTAssertEqual(try XCTUnwrap(progress(face())), expected, accuracy: 0.01)
        }
        XCTAssertEqual(guide.reading?.step, 0)

        XCTAssertEqual(try XCTUnwrap(progress(face(yaw: -0.3))), 0, accuracy: 0.01)    // wrong way
        XCTAssertEqual(try XCTUnwrap(progress(face(yaw: 0.11))), 0.3, accuracy: 0.01)  // half way there
        XCTAssertEqual(guide.reading?.step, 1)
        XCTAssertEqual(try XCTUnwrap(guide.reading?.yaw), 0.11, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(guide.reading?.pitch), 0, accuracy: 0.001)
        XCTAssertNil(progress(nil))
    }

    func testSixStepsThenDone() {
        var guide = PoseGuide()
        let poses = [face(), face(yaw: 0.3), face(yaw: -0.3), face(pitch: 0.4), face(pitch: 0.7), face()]
        for (index, pose) in poses.enumerated() {
            _ = guide.feed(pose, imageSize: frame)
            _ = guide.feed(pose, imageSize: frame)
            XCTAssertEqual(guide.feed(pose, imageSize: frame), .capture(index))
        }
        XCTAssertEqual(guide.feed(face(), imageSize: frame), .done)
        XCTAssertEqual(PoseGuide.cues.count, 6)
    }
}
