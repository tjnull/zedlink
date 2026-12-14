import XCTest
@testable import ZedLink

final class RemoteImageTests: XCTestCase {
    func testImagesFollowEntryAndProjectIdentity() throws {
        let row: [String: Any] = ["kind": "tool", "image_ids": ["1", "1", "18446744073709551615", "invalid"]]
        let meta = try XCTUnwrap(NativeEntryMeta.page([row], count: 1)[0])
        let sources = RemoteImage.entries(meta.imageIDs, index: 120, scope: ["first"])
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(sources[1].params["image_id"] as? String, "18446744073709551615")
        XCTAssertEqual(sources[1].params["entry_index"] as? Int, 120)
        XCTAssertNotEqual(sources, RemoteImage.entries(meta.imageIDs, index: 120, scope: ["second"]))
        XCTAssertNil(NativeEntryMeta.page([row], count: 2)[0])
        XCTAssertTrue(RemoteImage.supports("screens/Example.JPG"))
        XCTAssertFalse(RemoteImage.supports("example.svg"))
    }

    func testImageEnvelopeLimits() {
        XCTAssertNil(RemoteImage.decode(["mime_type": "image/svg+xml", "data": "YQ=="]))
        XCTAssertNil(RemoteImage.decode(["mime_type": "image/png", "data": "bad!"]))
        XCTAssertNil(RemoteImage.decode(["mime_type": "image/png", "data": String(repeating: "a", count: 2_796_208)]))
        XCTAssertEqual(RemoteImage.decode(["mime_type": "image/png", "data": "YQ=="]), Data([97]))
    }
}
