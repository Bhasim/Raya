import XCTest
@testable import Afterglow

/// A plane mesh's triangle indices as ARKit hands them over: signed 16-bit. A negative one
/// stopped the app in `RoomModel.update` (build 7). ARPlaneGeometry cannot be made outside ARKit,
/// so the conversion is tested on its own.
final class RoomModelTests: XCTestCase {
    func testOrdinaryIndicesPassThrough() {
        XCTAssertEqual(RoomModel.triangleIndices([0, 1, 2, 0, 2, 3], vertexCount: 4), [0, 1, 2, 0, 2, 3])
    }

    /// Past 32767 the 16 bits read as negative; they are the same bits as the unsigned index.
    func testNegativeIndexIsReadAsUnsigned() {
        let raw: [Int16] = [0, 32767, Int16.min, 0, Int16.min, -25536]
        XCTAssertEqual(RoomModel.triangleIndices(raw, vertexCount: 40001), [0, 32767, 32768, 0, 32768, 40000])
    }

    /// An index with no vertex takes its whole triangle with it, so the triangles after it stay
    /// in step.
    func testTriangleWithoutAVertexIsDroppedWhole() {
        XCTAssertEqual(RoomModel.triangleIndices([0, 1, 2, 0, -1, 3, 0, 2, 3], vertexCount: 4), [0, 1, 2, 0, 2, 3])
        XCTAssertEqual(RoomModel.triangleIndices([0, 1, 4, 1, 2, 3], vertexCount: 4), [1, 2, 3])
    }

    func testIncompleteTriangleIsDropped() {
        XCTAssertEqual(RoomModel.triangleIndices([0, 1, 2, 3, 0], vertexCount: 4), [0, 1, 2])
        XCTAssertEqual(RoomModel.triangleIndices([], vertexCount: 0), [])
    }
}
