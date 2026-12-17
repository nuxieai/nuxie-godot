import XCTest
@testable import NuxieGodotBridge

final class NuxStandaloneBridgeTests: XCTestCase {
  func testStandalonePreloadBypassesCloudSessionGuard() {
    let runtime = NuxieGodotRuntime()
    let done = expectation(description: "standalone preload rejects with bundleNotFound rather than sessionExpired")
    var rejectedCode: String?
    runtime.invoke(
      "nuxPreload",
      arguments: ["sourceJson": "{\"kind\":\"app_bundle\",\"name\":\"nonexistent_standalone_bundle\"}"],
      resolve: { _ in XCTFail("Expected missing bundle error"); done.fulfill() },
      reject: { code, _, _ in
        rejectedCode = code
        done.fulfill()
      }
    )
    wait(for: [done], timeout: 5.0)
    XCTAssertEqual(rejectedCode, "bundleNotFound")
  }
}
