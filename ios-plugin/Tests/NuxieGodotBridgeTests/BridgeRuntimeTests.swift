import Darwin
import Foundation
import XCTest
import Nuxie
@testable import NuxieGodotBridge

final class BridgeRuntimeTests: XCTestCase {
  private func invoke(_ bridge: NuxieGodotRuntime, _ method: String, _ arguments: [String: Any]) async -> (Any?, String?) {
    await withCheckedContinuation { continuation in
      bridge.invoke(method, arguments: arguments,
        resolve: { value in continuation.resume(returning: (value, nil)) },
        reject: { code, message, _ in
          continuation.resume(returning: (nil, code == "nativeError" ? "\(code): \(message)" : code))
        })
    }
  }

  private func configure(_ bridge: NuxieGodotRuntime, session: String, apiKey: String = "pk_test_godot_lifecycle", experiencesEnabled: Bool = true) async -> (Any?, String?) {
    let input: [String: Any] = ["contract": 1, "session": session, "apiKey": apiKey,
      "environment": "development", "logLevel": "none", "experiencesEnabled": experiencesEnabled,
      "purchaseHandlingMode": "observer", "externalBilling": false]
    let json = String(decoding: try! JSONSerialization.data(withJSONObject: input), as: UTF8.self)
    return await invoke(bridge, "configure", ["configuration": json])
  }

  private func parseObject(_ value: Any?) throws -> [String: Any] {
    let raw = try XCTUnwrap(value as? String)
    let data = try XCTUnwrap(raw.data(using: .utf8))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  @MainActor func testInvalidatedRuntimeCanTearDownRetainedSetup() async {
    setenv("NUXIE_GODOT_API_ENDPOINT", "http://127.0.0.1:1", 1)
    defer { unsetenv("NUXIE_GODOT_API_ENDPOINT") }
    let original = NuxieGodotRuntime()
    let initial = await configure(original, session: "original").1
    XCTAssertNil(initial)
    original.invalidate()
    let detached = await invoke(original, "getIdentity", ["session": "original"]).1
    XCTAssertEqual(detached, "sessionExpired")
    XCTAssertTrue(NuxieSDK.shared.isSetup, "Invalidation retains the global native setup")

    let replacement = NuxieGodotRuntime()
    let conflicting = await configure(replacement, session: "replacement", experiencesEnabled: false).1
    XCTAssertEqual(conflicting, "alreadyConfigured")
    let shutdown = await invoke(replacement, "shutdown", ["session": "replacement"]).1
    XCTAssertNil(shutdown, "A recreated runtime can tear down the orphaned Godot setup")
    XCTAssertFalse(NuxieSDK.shared.isSetup)
    let fresh = await configure(replacement, session: "fresh", experiencesEnabled: false).1
    XCTAssertNil(fresh)
    _ = await invoke(replacement, "shutdown", ["session": "fresh"])
  }

  @MainActor func testShutdownCannotDetachAnotherRuntime() async {
    setenv("NUXIE_GODOT_API_ENDPOINT", "http://127.0.0.1:1", 1)
    defer { unsetenv("NUXIE_GODOT_API_ENDPOINT") }
    let owner = NuxieGodotRuntime()
    let initial = await configure(owner, session: "owner").1
    XCTAssertNil(initial)
    let foreign = await invoke(NuxieGodotRuntime(), "shutdown", ["session": "foreign"]).1
    XCTAssertEqual(foreign, "sessionExpired")
    XCTAssertTrue(NuxieSDK.shared.isSetup)
    let identity = await invoke(owner, "getIdentity", ["session": "owner"]).1
    XCTAssertNil(identity)
    _ = await invoke(owner, "shutdown", ["session": "owner"])
  }

  func testShutdownAcknowledgesAnAlreadyDetachedSDK() async {
    let result = await invoke(NuxieGodotRuntime(), "shutdown", ["session": "old-session"]).1
    XCTAssertNil(result)
  }

  func testDetachedSessionFailsInsteadOfHanging() async {
    let bridge = NuxieGodotRuntime()
    let completed = expectation(description: "settled")
    bridge.invoke("getIdentity", arguments: ["session": "missing"], resolve: { _ in
      XCTFail("An unattached runtime must not read identity"); completed.fulfill()
    }, reject: { code, _, _ in
      XCTAssertEqual(code, "sessionExpired"); completed.fulfill()
    })
    await fulfillment(of: [completed], timeout: 5)
  }

  @MainActor func testSyncFeaturesSpendRefreshNavigateAndResetOverLoopback() async throws {
    let server = try LoopbackSyncServer(initialEnergy: 10)
    defer { server.stop() }
    setenv("NUXIE_GODOT_API_ENDPOINT", server.endpoint, 1)
    defer { unsetenv("NUXIE_GODOT_API_ENDPOINT") }

    let bridge = NuxieGodotRuntime()
    let session = UUID().uuidString
    let apiKey = "pk_test_godot_sync_\(UUID().uuidString)"
    let (configured, configureError) = await configure(bridge, session: session, apiKey: apiKey, experiencesEnabled: false)
    XCTAssertNil(configureError)
    do {
      let configuredPayload = try parseObject(configured)
      XCTAssertEqual(configuredPayload["nativeVersion"] as? String, "0.15.0")

      let (_, identifyError) = await invoke(bridge, "identify", ["session": session, "customerId": "player-42", "properties": "{}"])
      XCTAssertNil(identifyError)

      let (featureRaw, featureError) = await invoke(bridge, "hasFeature", [
        "session": session,
        "featureId": "energy",
        "options": "{\"requiredBalance\":1,\"refresh\":true}",
      ])
      XCTAssertNil(featureError)
      let energy = try parseObject(featureRaw)
      XCTAssertEqual(energy["featureId"] as? String, "energy")
      XCTAssertEqual(energy["allowed"] as? Bool, true)
      XCTAssertEqual(energy["isMetered"] as? Bool, true)
      XCTAssertEqual(energy["balance"] as? Int, 10)

      let (spendRaw, spendError) = await invoke(bridge, "spendFeature", [
        "session": session,
        "featureId": "energy",
        "options": "{\"amount\":2,\"operation\":\"godot-op-1\"}",
      ])
      XCTAssertNil(spendError)
      let spend = try parseObject(spendRaw)
      XCTAssertEqual(spend["featureId"] as? String, "energy")
      XCTAssertEqual(spend["operation"] as? String, "godot-op-1")
      XCTAssertEqual(spend["amount"] as? Int, 2)
      XCTAssertEqual(spend["spent"] as? Bool, true)
      XCTAssertEqual(spend["balance"] as? Int, 8)
      XCTAssertEqual(spend["unlimited"] as? Bool, false)

      let (refreshedRaw, refreshError) = await invoke(bridge, "refreshFeatures", ["session": session])
      XCTAssertNil(refreshError)
      let refreshedAll = try XCTUnwrap((try parseObject(refreshedRaw))["all"] as? [String: Any])
      let refreshedEnergy = try XCTUnwrap(refreshedAll["energy"] as? [String: Any])
      XCTAssertEqual(refreshedEnergy["balance"] as? Int, 8)

      let (navRaw, navError) = await invoke(bridge, "navigate", ["session": session, "url": "https://example.com/offer"])
      XCTAssertNil(navError)
      XCTAssertEqual((try parseObject(navRaw))["handled"] as? Bool, false)

      let (_, triggerError) = await invoke(bridge, "trigger", ["session": session, "event": "godot_probe", "properties": "{\"level\":3}"])
      XCTAssertNil(triggerError)

      let (_, resetError) = await invoke(bridge, "reset", ["session": session])
      XCTAssertNil(resetError)
      let (identityRaw, identityError) = await invoke(bridge, "getIdentity", ["session": session])
      XCTAssertNil(identityError)
      XCTAssertEqual((try parseObject(identityRaw))["isIdentified"] as? Bool, false)

      let (_, shutdownError) = await invoke(bridge, "shutdown", ["session": session])
      XCTAssertNil(shutdownError)
      XCTAssertFalse(NuxieSDK.shared.isSetup)
    } catch {
      _ = await invoke(bridge, "shutdown", ["session": session])
      throw error
    }
  }

  @MainActor func testWebSurfaceSessionAndClaimBridgeOverLoopback() async throws {
    let server = try LoopbackSyncServer(initialEnergy: 10)
    defer { server.stop() }
    setenv("NUXIE_GODOT_API_ENDPOINT", server.endpoint, 1)
    defer { unsetenv("NUXIE_GODOT_API_ENDPOINT") }

    let bridge = NuxieGodotRuntime()
    let (preCanHandleRaw, preCanHandleError) = await invoke(bridge, "canHandleWebClaimUrl", [
      "url": "https://demo.nuxie.app/r/tok_loopback_0123456789",
      "options": "{}",
    ])
    XCTAssertNil(preCanHandleError)
    XCTAssertEqual((try parseObject(preCanHandleRaw))["canHandle"] as? Bool, true)

    let session = UUID().uuidString
    let apiKey = "pk_test_godot_websession_\(UUID().uuidString)"
    let (_, configureError) = await configure(bridge, session: session, apiKey: apiKey, experiencesEnabled: false)
    XCTAssertNil(configureError)
    do {
      let (preparedRaw, prepareError) = await invoke(bridge, "prepareWebSession", [
        "session": session,
        "request": "{\"authoredExperienceId\":\"auth_paywall\",\"targetRoute\":\"checkout\",\"targetParams\":{\"plan\":\"annual\"},\"persistedState\":{\"step\":2,\"flags\":[\"a\",true]}}",
      ])
      XCTAssertNil(prepareError)
      let prepared = try parseObject(preparedRaw)
      XCTAssertEqual(prepared["sessionId"] as? String, "wss_loopback_1")
      XCTAssertEqual(prepared["sessionUrl"] as? String, "https://demo.nuxie.app/s/wss_loopback_1")
      XCTAssertEqual(prepared["precreatedStripeSessionId"] as? String, "cs_loopback_1")

      let (statusRaw, statusError) = await invoke(bridge, "getWebSessionStatus", [
        "session": session,
        "sessionId": "wss_loopback_1",
      ])
      XCTAssertNil(statusError)
      let status = try parseObject(statusRaw)
      XCTAssertEqual(status["sessionId"] as? String, "wss_loopback_1")
      XCTAssertEqual(status["status"] as? String, "completed")
      XCTAssertEqual(status["returnRoute"] as? String, "thanks")
      XCTAssertEqual(status["returnMode"] as? String, "push")
      XCTAssertEqual(status["claimToken"] as? String, "tok_loopback_0123456789")

      let (deepLinkRaw, deepLinkError) = await invoke(bridge, "handleDeepLink", [
        "session": session,
        "url": "https://demo.nuxie.app/r/tok_loopback_0123456789",
        "options": "{}",
      ])
      XCTAssertNil(deepLinkError)
      let deepLinkResult = try XCTUnwrap((try parseObject(deepLinkRaw))["result"] as? [String: Any])
      XCTAssertEqual(deepLinkResult["sessionId"] as? String, "wss_loopback_1")

      let (unmatchedRaw, unmatchedError) = await invoke(bridge, "handleDeepLink", [
        "session": session,
        "url": "https://demo.nuxie.app/not-a-claim",
        "options": "{}",
      ])
      XCTAssertNil(unmatchedError)
      XCTAssertTrue((try parseObject(unmatchedRaw))["result"] is NSNull)

      let (redeemUrlRaw, redeemUrlError) = await invoke(bridge, "redeemWebClaimUrl", [
        "session": session,
        "url": "https://demo.nuxie.app/r/tok_loopback_0123456789",
        "options": "{}",
      ])
      XCTAssertNil(redeemUrlError)
      let redeemed = try parseObject(redeemUrlRaw)
      XCTAssertEqual(redeemed["isWebSessionReturn"] as? Bool, true)
      XCTAssertEqual(redeemed["sessionId"] as? String, "wss_loopback_1")
      XCTAssertEqual(redeemed["authoredExperienceId"] as? String, "auth_paywall")
      XCTAssertEqual(redeemed["returnRoute"] as? String, "thanks")
      XCTAssertEqual(redeemed["returnMode"] as? String, "push")
      XCTAssertEqual(redeemed["cancelled"] as? Bool, false)

      let (_, invalidUrlError) = await invoke(bridge, "redeemWebClaimUrl", [
        "session": session,
        "url": "https://demo.nuxie.app/not-a-claim",
        "options": "{}",
      ])
      XCTAssertEqual(invalidUrlError, "invalid_url")

      let (redeemTokRaw, redeemTokError) = await invoke(bridge, "redeemWebClaimToken", [
        "session": session,
        "token": "tok_loopback_0123456789",
      ])
      XCTAssertNil(redeemTokError)
      XCTAssertEqual((try parseObject(redeemTokRaw))["sessionId"] as? String, "wss_loopback_1")

      let (_, reconcileError) = await invoke(bridge, "reconcilePendingWebSession", ["session": session])
      XCTAssertNil(reconcileError)

      let (_, resetError) = await invoke(bridge, "reset", ["session": session])
      XCTAssertNil(resetError)

      let staleSessionJson = try XCTUnwrap(preparedRaw as? String)
      let (_, mismatchError) = await invoke(bridge, "openWebSession", [
        "session": session,
        "webSession": staleSessionJson,
      ])
      XCTAssertEqual(mismatchError, "web_session_identity_mismatch")

      let (_, missingArgError) = await invoke(bridge, "openWebSession", [
        "session": session,
      ])
      XCTAssertEqual(missingArgError, "invalidArgument")

      let (_, shutdownError) = await invoke(bridge, "shutdown", ["session": session])
      XCTAssertNil(shutdownError)
    } catch {
      _ = await invoke(bridge, "shutdown", ["session": session])
      throw error
    }
  }
}

private final class LoopbackSyncServer: @unchecked Sendable {
  let endpoint: String
  private let listenFd: Int32
  private let lock = NSLock()
  private var stopped = false
  private var balance: Int
  private var factsRevision: Int64 = 1
  private var takenByInstall: [String: Int64] = [:]
  private var personByInstall: [String: String] = [:]

  init(initialEnergy: Int) throws {
    self.balance = initialEnergy
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bound == 0, Darwin.listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EIO)
    }
    var boundAddr = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &boundAddr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.getsockname(fd, $0, &len)
      }
    }
    let port = UInt16(bigEndian: boundAddr.sin_port)
    self.listenFd = fd
    self.endpoint = "http://127.0.0.1:\(port)"
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.acceptLoop()
    }
  }

  func stop() {
    lock.withLock { stopped = true }
    Darwin.shutdown(listenFd, SHUT_RDWR)
    Darwin.close(listenFd)
  }

  private func acceptLoop() {
    while true {
      if lock.withLock({ stopped }) { return }
      var clientAddr = sockaddr_in()
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      let client = withUnsafeMutablePointer(to: &clientAddr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.accept(listenFd, $0, &len)
        }
      }
      if client < 0 {
        if lock.withLock({ stopped }) { return }
        continue
      }
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        self?.handle(client)
      }
    }
  }

  private func handle(_ client: Int32) {
    defer { Darwin.close(client) }
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    var headerEnd: Int?
    var contentLength = 0
    while true {
      let count = Darwin.recv(client, &chunk, chunk.count, 0)
      if count <= 0 { break }
      buffer.append(chunk, count: count)
      if headerEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
        headerEnd = range.upperBound
        let headerText = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
        for line in headerText.split(separator: "\r\n") {
          if line.lowercased().hasPrefix("content-length:") {
            contentLength = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
          }
        }
      }
      if let end = headerEnd, buffer.count >= end + contentLength { break }
    }
    guard let end = headerEnd else { return }
    let headerText = String(decoding: buffer[..<end], as: UTF8.self)
    let firstLine = headerText.split(separator: "\r\n").first ?? ""
    let parts = firstLine.split(separator: " ")
    let path = parts.count >= 2 ? String(parts[1]).split(separator: "?").first.map(String.init) ?? "/" : "/"
    let bodyData = buffer.subdata(in: end..<min(buffer.count, end + contentLength))
    let bodyObject = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]

    let now = "2026-12-16T00:00:00.000000Z"
    let responseObject: [String: Any]
    switch path {
    case "/v1/sync":
      let install = bodyObject["install"] as? String ?? ""
      let items = bodyObject["items"] as? [[String: Any]] ?? []
      let maxItemN = items.compactMap { ($0["n"] as? NSNumber)?.int64Value }.max() ?? 0
      let initialPersonId = (bodyObject["person"] as? [String: Any])?["id"] as? String ?? "anonymous"
      let (taken, personId, currentBalance, rev) = lock.withLock { () -> (Int64, String, Int, Int64) in
        var currentPerson = personByInstall[install] ?? initialPersonId
        for item in items {
          if let kind = item["kind"] as? String, kind == "identify" || kind == "reset",
             let nextId = item["id"] as? String, !nextId.isEmpty {
            currentPerson = nextId
          }
        }
        personByInstall[install] = currentPerson
        let nextTaken = max(takenByInstall[install] ?? 0, maxItemN)
        takenByInstall[install] = nextTaken
        return (nextTaken, currentPerson, balance, factsRevision)
      }
      responseObject = [
        "taken": taken,
        "now": now,
        "id": personId,
        "heard": now,
        "revision": rev,
        "published": ["tag": "godot-test", "experiences": [], "counted_events": []],
        "facts": [
          "revision": rev,
          "properties": [:],
          "access": [
            "premium": ["ends": NSNull(), "changed": now],
            "energy": ["ends": NSNull(), "changed": now, "balance": currentBalance, "unlimited": false],
          ],
          "assignments": [:],
        ],
      ]
    case "/v1/spend":
      let feature = bodyObject["feature"] as? String ?? "energy"
      let amount = bodyObject["amount"] as? Int ?? 1
      let operation = bodyObject["operation"] as? String ?? "op"
      let (newBalance, rev) = lock.withLock { () -> (Int, Int64) in
        balance = max(0, balance - amount)
        factsRevision += 1
        return (balance, factsRevision)
      }
      responseObject = [
        "now": now,
        "operation": operation,
        "feature": feature,
        "amount": amount,
        "spent": true,
        "reason": NSNull(),
        "balance": newBalance,
        "unlimited": false,
        "facts": [
          "revision": rev,
          "properties": [:],
          "access": [
            "premium": ["ends": NSNull(), "changed": now],
            "energy": ["ends": NSNull(), "changed": now, "balance": newBalance, "unlimited": false],
          ],
          "assignments": [:],
        ],
      ]
    case "/v1/events":
      let events = bodyObject["events"] as? [Any] ?? []
      responseObject = ["accepted": events.count, "now": now]
    case "/v1/published":
      responseObject = ["tag": "godot-test", "experiences": [], "counted_events": []]
    case "/v1/wait":
      Thread.sleep(forTimeInterval: 0.25)
      responseObject = ["changed": false]
    case "/v1/web/sessions/prepare":
      responseObject = [
        "session_id": "wss_loopback_1",
        "session_url": "https://demo.nuxie.app/s/wss_loopback_1",
        "expires_at": "2099-01-01T00:00:00.000000Z",
        "precreated_stripe_session_id": "cs_loopback_1",
      ]
    case "/v1/web/sessions/wss_loopback_1/status":
      responseObject = [
        "session_id": "wss_loopback_1",
        "status": "completed",
        "authored_experience_id": "auth_paywall",
        "target_route": "checkout",
        "return_route": "thanks",
        "return_params": ["plan": "annual"],
        "return_mode": "push",
        "persisted_state": ["step": 3],
        "claim_token": "tok_loopback_0123456789",
        "completed_at": "2026-12-16T00:05:00.000000Z",
        "expires_at": "2099-01-01T00:00:00.000000Z",
      ]
    case "/v1/web/claims/redeem":
      responseObject = [
        "status": "redeemed",
        "outcome": "same_person",
        "kind": "web_session_return",
        "person_id": "p1",
        "entitlements": ["pro": true],
        "features": [:],
        "customer_properties": ["goal": "focus"],
        "authored_experience_id": "auth_paywall",
        "return_route": "thanks",
        "return_params": ["plan": "annual"],
        "return_mode": "push",
        "persisted_state": ["step": 3],
        "session_id": "wss_loopback_1",
        "cancelled": false,
      ]
    default:
      responseObject = ["error": "not_found"]
    }
    let payload = (try? JSONSerialization.data(withJSONObject: responseObject)) ?? Data("{}".utf8)
    let status = path.hasPrefix("/v1/") ? "200 OK" : "404 Not Found"
    let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
    var response = Data(header.utf8)
    response.append(payload)
    response.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var sent = 0
      while sent < response.count {
        let written = Darwin.send(client, base.advanced(by: sent), response.count - sent, 0)
        if written <= 0 { break }
        sent += written
      }
    }
  }
}
