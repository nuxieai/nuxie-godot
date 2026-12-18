import Foundation
import XCTest
import Nux
@testable import NuxieGodotBridge

final class NuxStandaloneBridgeTests: XCTestCase {
  private static let rfc8032PubKey = "nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="

  private func parseJSONObject(_ text: String) throws -> [String: Any] {
    let data = try XCTUnwrap(text.data(using: .utf8))
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func nestedListWire(depth: Int) -> [String: Any] {
    var current: [String: Any] = ["t": "null"]
    for _ in 0..<depth {
      current = ["t": "list", "v": [current]]
    }
    return current
  }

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

  func testErrorCodeAndMessageMapsSharedFailuresAndNuxErrors() {
    XCTAssertEqual(
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxBridgeFailure(code: "noHostViewController", message: "no host")).0,
      "noHostViewController"
    )
    XCTAssertEqual(
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxError.bundleNotFound("missing")).0,
      "bundleNotFound"
    )
    XCTAssertEqual(
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxError.rollbackRejected(bundleId: "com.example.bundle", highestVersion: 2, candidateVersion: 1)).0,
      "rollbackRejected"
    )
    XCTAssertEqual(
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxError.invalidSignature("bad sig")).0,
      "invalidSignature"
    )
  }

  @MainActor
  func testPresentRejectsInlineOnlyAndPreCanceledTimeoutSession() async {
    let bridge = GodotNuxStandaloneBridge { _ in }

    let inlinePayload = """
    {
      "sessionId": "sess-inline-only",
      "source": {"kind": "app_bundle", "name": "intro.nux"},
      "presentationMode": "inline_only"
    }
    """
    XCTAssertThrowsError(try bridge.present(startPayloadJson: inlinePayload)) { error in
      XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "unsupportedOperation")
    }

    await bridge.dismiss(sessionId: "sess-timed-out", reason: "present_timeout")
    let modalPayload = """
    {
      "sessionId": "sess-timed-out",
      "source": {"kind": "app_bundle", "name": "intro.nux"},
      "presentationMode": "automatic"
    }
    """
    XCTAssertThrowsError(try bridge.present(startPayloadJson: modalPayload)) { error in
      XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "operationTimeout")
    }
  }

  func testConformanceSourceAndTrustPolicyVectors() throws {
    let validSources: [[String: Any]] = [
      ["kind": "app_bundle", "name": "intro.nux"],
      [
        "kind": "archive",
        "path": "/var/mobile/nux/intro.nux",
        "trust": [
          "kind": "signed",
          "publicKeys": [["key": Self.rfc8032PubKey]],
          "bundleId": "com.example.onboarding",
        ],
      ],
      [
        "kind": "directory",
        "path": "/var/mobile/nux/intro",
        "trust": ["kind": "development"],
      ],
      [
        "kind": "remote",
        "url": "https://cdn.example.com/bundles/intro.nux",
        "trust": [
          "kind": "signed",
          "publicKeys": [["id": "rfc8032-v1", "key": Self.rfc8032PubKey]],
          "bundleId": "com.example.onboarding",
          "minimumVersion": 2,
          "enforceExpiration": true,
          "clockSkewToleranceMs": 300000,
          "enforceMonotonicVersion": true,
          "antiRollbackTrustDomain": "com.example.prod.v1",
          "watermarkStoragePath": "/tmp/nux/anti-rollback.json",
        ],
        "cachePolicy": "cache_first_then_refresh",
      ],
      [
        "kind": "remote",
        "url": "https://cdn.example.com/bundles/preview.nux",
        "trust": ["kind": "unsigned_remote_unsafe"],
        "cachePolicy": "network_first_with_fallback",
      ],
      [
        "kind": "remote",
        "url": "http://127.0.0.1:4173/intro.nux",
        "trust": ["kind": "development", "allowLoopbackHttp": true],
        "cachePolicy": "cache_only",
      ],
    ]
    for source in validSources {
      _ = try NuxBridgeWire.parseBundle(source)
    }

    let remoteSigned = try NuxBridgeWire.parseTrustPolicy([
      "kind": "signed",
      "publicKeys": [["id": "rfc8032-v1", "key": Self.rfc8032PubKey]],
      "bundleId": "com.example.onboarding",
      "minimumVersion": 2,
      "enforceExpiration": true,
      "clockSkewToleranceMs": 300000,
      "enforceMonotonicVersion": true,
      "antiRollbackTrustDomain": "com.example.prod.v1",
      "watermarkStoragePath": "/tmp/nux/anti-rollback.json",
    ])
    guard case .signed(_, let bundleId, let minVersion, let enforceExp, let skew, let antiRollback) = remoteSigned else {
      return XCTFail("Expected signed trust policy")
    }
    XCTAssertEqual(bundleId, "com.example.onboarding")
    XCTAssertEqual(minVersion, 2)
    XCTAssertTrue(enforceExp)
    XCTAssertEqual(skew, 300.0, accuracy: 0.001)
    XCTAssertEqual(antiRollback?.trustDomain, "com.example.prod.v1")
    XCTAssertEqual(antiRollback?.storageURL?.path, "/tmp/nux/anti-rollback.json")

    let invalidSources: [([String: Any], String)] = [
      (["name": "intro.nux"], "invalidArgument"),
      (["kind": "data", "bytes": "UEsDBAoAAAAAAA=="], "invalidArgument"),
      (["kind": "app_bundle", "name": ""], "invalidArgument"),
      (["kind": "directory", "path": "", "trust": ["kind": "development"]], "invalidArgument"),
      (["kind": "archive", "path": "/tmp/intro.nux"], "invalidTrustPolicy"),
      ([
        "kind": "remote",
        "url": "",
        "trust": [
          "kind": "signed",
          "publicKeys": [["key": Self.rfc8032PubKey]],
          "bundleId": "com.example.onboarding",
        ],
      ], "invalidURL"),
      ([
        "kind": "remote",
        "url": "http://127.0.0.1:4173/intro.nux",
        "trust": ["kind": "development", "allowLoopbackHttp": false],
        "cachePolicy": "cache_first_then_refresh",
      ], "invalidURL"),
    ]
    for (wire, expectedCode) in invalidSources {
      XCTAssertThrowsError(try NuxBridgeWire.parseBundle(wire)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, expectedCode)
      }
    }

    let invalidTrustPolicies: [([String: Any], String)] = [
      ([:], "invalidTrustPolicy"),
      (["kind": "allow_anything"], "invalidTrustPolicy"),
      (["kind": "signed", "publicKeys": [], "bundleId": "com.example.app"], "invalidTrustPolicy"),
      ([
        "kind": "signed",
        "publicKeys": [["id": "bad", "key": "not-a-valid-ed25519-key"]],
        "bundleId": "com.example.app",
      ], "invalidPublicKey"),
      ([
        "kind": "signed",
        "publicKeys": [["key": Self.rfc8032PubKey]],
        "bundleId": "   ",
      ], "invalidTrustPolicy"),
      ([
        "kind": "signed",
        "publicKeys": [["key": Self.rfc8032PubKey]],
        "bundleId": "com.example.app",
        "minimumVersion": 0,
      ], "invalidTrustPolicy"),
      ([
        "kind": "signed",
        "publicKeys": [["key": Self.rfc8032PubKey]],
        "bundleId": "com.example.app",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": 12345,
      ], "invalidTrustPolicy"),
    ]
    for (wire, expectedCode) in invalidTrustPolicies {
      XCTAssertThrowsError(try NuxBridgeWire.parseTrustPolicy(wire)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, expectedCode)
      }
    }
  }

  func testConformancePoliciesAndValueLosslessTemporalAndGuards() throws {
    XCTAssertEqual(try NuxBridgeWire.parseCachePolicy("cache_first_then_refresh"), .cacheFirstThenRefresh)
    XCTAssertEqual(try NuxBridgeWire.parseCachePolicy("network_first_with_fallback"), .networkFirstWithFallback)
    XCTAssertEqual(try NuxBridgeWire.parseCachePolicy("cache_only"), .cacheOnly)
    for invalid in ["", "cacheFirstThenRefresh", "no_cache"] {
      XCTAssertThrowsError(try NuxBridgeWire.parseCachePolicy(invalid)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidArgument")
      }
    }

    XCTAssertEqual(try NuxBridgeWire.parsePresentationMode("automatic"), .automatic)
    XCTAssertEqual(try NuxBridgeWire.parsePresentationMode("inline_only"), .inlineOnly)
    XCTAssertEqual(try NuxBridgeWire.parsePresentationMode("native_modals"), .nativeModals)
    for invalid in ["", "inlineOnly", "fullscreen"] {
      XCTAssertThrowsError(try NuxBridgeWire.parsePresentationMode(invalid)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidArgument")
      }
    }

    XCTAssertEqual(try NuxBridgeWire.parseColorScheme("system"), .system)
    XCTAssertEqual(try NuxBridgeWire.parseColorScheme("light"), .light)
    XCTAssertEqual(try NuxBridgeWire.parseColorScheme("dark"), .dark)
    for invalid in ["", "DARK", "auto"] {
      XCTAssertThrowsError(try NuxBridgeWire.parseColorScheme(invalid)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidArgument")
      }
    }

    // Lossless 64-bit temporal strings for GDScript double-precision JSON safety.
    let largePositive: Int64 = 9_007_199_254_740_993
    let largeNegative: Int64 = -9_007_199_254_740_993
    let encodedMoment = NuxBridgeWire.encodeValue(.momentMilliseconds(largePositive), stringifyInt64: true)
    XCTAssertEqual(encodedMoment["t"] as? String, "moment_ms")
    XCTAssertEqual(encodedMoment["v"] as? String, "9007199254740993")
    XCTAssertEqual(try NuxBridgeWire.parseValue(encodedMoment), .momentMilliseconds(largePositive))

    let encodedDuration = NuxBridgeWire.encodeValue(.durationMilliseconds(largeNegative), stringifyInt64: true)
    XCTAssertEqual(encodedDuration["t"] as? String, "duration_ms")
    XCTAssertEqual(encodedDuration["v"] as? String, "-9007199254740993")
    XCTAssertEqual(try NuxBridgeWire.parseValue(encodedDuration), .durationMilliseconds(largeNegative))

    // Valid nested record + unicode + temporal conformance vector.
    let nested = try NuxBridgeWire.parseValue([
      "t": "record",
      "v": [
        "greeting": ["t": "string", "v": "Hello Nuxie 🌍"],
        "scores": ["t": "list", "v": [["t": "number", "v": -10], ["t": "number", "v": 99.5]]],
        "joinedAt": ["t": "moment_ms", "v": 1_735_689_600_000],
        "retryAfter": ["t": "duration_ms", "v": -250],
      ],
    ])
    guard case .record(let fields) = nested else { return XCTFail("Expected record") }
    XCTAssertEqual(fields["greeting"], .string("Hello Nuxie 🌍"))
    XCTAssertEqual(fields["joinedAt"], .momentMilliseconds(1_735_689_600_000))
    XCTAssertEqual(fields["retryAfter"], .durationMilliseconds(-250))

    // Strict CFBoolean vs number/int & nesting depth guards.
    let invalidValues: [[String: Any]] = [
      ["v": 1],
      ["t": "bytes", "v": "AAAA"],
      ["t": "number", "v": kCFBooleanTrue as Any],
      ["t": "duration_ms", "v": kCFBooleanTrue as Any],
      ["t": "moment_ms", "v": kCFBooleanFalse as Any],
      ["t": "bool", "v": NSNumber(value: 1)],
      ["t": "string", "v": 42],
      ["t": "list", "v": "not-a-list"],
      ["t": "record", "v": []],
      nestedListWire(depth: 65),
    ]
    for invalid in invalidValues {
      XCTAssertThrowsError(try NuxBridgeWire.parseValue(invalid)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidValue")
      }
    }
    XCTAssertThrowsError(try NuxBridgeWire.parseValue(nestedListWire(depth: 33), maxDepth: 32)) { error in
      XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidValue")
    }
  }

  func testConformanceExternStoreAndEventEnvelopeSerialization() throws {
    XCTAssertEqual(try NuxBridgeWire.parseExternResult(json: #"{"kind":"ok"}"#), .ok(nil))
    XCTAssertEqual(
      try NuxBridgeWire.parseExternResult(json: #"{"kind":"ok","value":{"t":"duration_ms","v":"9007199254740993"}}"#),
      .ok(.durationMilliseconds(9_007_199_254_740_993))
    )
    XCTAssertEqual(
      try NuxBridgeWire.parseExternResult(json: #"{"kind":"fields","fields":[{"t":"string","v":"alice"},{"t":"number","v":3}]}"#),
      .fields([.string("alice"), .number(3)])
    )
    XCTAssertEqual(
      try NuxBridgeWire.parseExternResult(json: #"{"kind":"failure","code":"offline","reason":"no_network","message":"Device is offline."}"#),
      .failure(code: .offline, reason: "no_network", message: "Device is offline.")
    )
    for malformed in [
      #"{"kind":"unexpected"}"#,
      #"{"kind":"ok","value":{"t":"number","v":true}}"#,
      #"{"kind":"fields"}"#,
    ] {
      XCTAssertThrowsError(try NuxBridgeWire.parseExternResult(json: malformed)) { error in
        XCTAssertEqual(GodotNuxStandaloneBridge.errorCodeAndMessage(error).0, "invalidValue")
      }
    }

    let product = try XCTUnwrap(
      try NuxBridgeWire.parseStoreProductResponse(
        json: #"{"found":true,"product":{"id":"pro_annual","title":"Pro Annual","price":"$49.99","period":"year","perMonth":"$4.16","owned":false,"offer":{"kind":"free_trial","price":"$0.00","period":"day","units":7,"periods":1,"eligible":true}}}"#
      ).get()
    )
    XCTAssertEqual(product.id, "pro_annual")
    XCTAssertEqual(product.offer?.kind, .freeTrial)
    XCTAssertNil(try NuxBridgeWire.parseStoreProductResponse(json: #"{"found":false}"#).get())
    XCTAssertTrue(try NuxBridgeWire.parseStoreHasResponse(json: #"{"owned":true}"#).get())
    XCTAssertEqual(NuxBridgeWire.parseStorePurchaseStatus("completed"), .completed)
    XCTAssertEqual(NuxBridgeWire.parseStorePurchaseStatus("canceled"), .canceled)
    XCTAssertEqual(NuxBridgeWire.parseStorePurchaseStatus("cancelled"), .failed)
    XCTAssertEqual(NuxBridgeWire.parseStorePurchaseStatus("deferred"), .failed)
    XCTAssertEqual(NuxBridgeWire.parseStorePurchaseStatus(""), .failed)

    // Verify Godot outbound event envelope stamps standalone=true, handlerGeneration, and stringified Int64 temporals.
    let externEvent = NuxBridgeEvent.externCall(
      sessionId: "sess-1",
      requestId: "req-source-1",
      kind: "source",
      library: "acme/account",
      name: "profile",
      awaited: true,
      arguments: [
        "userId": .string("u_1"),
        "ttl": .durationMilliseconds(9_007_199_254_740_993),
      ],
      expiresAtMs: 1_735_689_630_000,
      handlerGeneration: 2
    )
    let externEnvelope = try parseJSONObject(try externEvent.envelopeJSONString(stringifyInt64: true))
    XCTAssertEqual(externEnvelope["standalone"] as? Bool, true)
    XCTAssertEqual(externEnvelope["name"] as? String, "nuxExternCall")
    let externPayload = try XCTUnwrap(externEnvelope["payload"] as? [String: Any])
    XCTAssertEqual(externPayload["handlerGeneration"] as? Int, 2)
    XCTAssertEqual(externPayload["library"] as? String, "acme/account")
    let args = try XCTUnwrap(externPayload["arguments"] as? [String: Any])
    let ttl = try XCTUnwrap(args["ttl"] as? [String: Any])
    XCTAssertEqual(ttl["t"] as? String, "duration_ms")
    XCTAssertEqual(ttl["v"] as? String, "9007199254740993")

    let outcomeEnvelope = try parseJSONObject(
      try NuxBridgeEvent.outcome(sessionId: "sess-3", outcome: .dismissed(reason: "user_closed"))
        .envelopeJSONString(stringifyInt64: true)
    )
    XCTAssertEqual(outcomeEnvelope["standalone"] as? Bool, true)
    XCTAssertEqual(outcomeEnvelope["name"] as? String, "nuxOutcome")
    let outcomePayload = try XCTUnwrap(outcomeEnvelope["payload"] as? [String: Any])
    XCTAssertEqual(outcomePayload["kind"] as? String, "dismissed")
    XCTAssertEqual(outcomePayload["reason"] as? String, "user_closed")
  }
}
