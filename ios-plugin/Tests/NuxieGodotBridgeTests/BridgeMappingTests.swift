import XCTest
import Nuxie
@testable import NuxieGodotBridge

final class BridgeMappingTests: XCTestCase {
  func testRestoreHasBoundedSettlement() async {
    let bridge = NuxiePurchaseDelegateBridge(timeoutSeconds: 0.01) { _, _ in }
    let result = await bridge.restorePurchases()
    guard case .failed = result else { return XCTFail("Missing controller reply must time out") }
  }

  func testRestoreCorrelationAndDuplicateCompletion() async {
    var bridge: NuxiePurchaseDelegateBridge!
    bridge = NuxiePurchaseDelegateBridge { name, payload in
      XCTAssertEqual(name, "restore")
      let id = payload["requestId"] as! String
      bridge.completeRestore(requestId: "wrong-id", payload: ["type": "failed"])
      bridge.completeRestore(requestId: id, payload: ["type": "restored"])
      bridge.completeRestore(requestId: id, payload: ["type": "failed"])
    }
    let result = await bridge.restorePurchases()
    guard case .restored = result else { return XCTFail("Matching first result wins") }
  }

  func testPurchaseProductWithNilPlacementSerializesCleanly() async {
    let product = StoreProduct(
      productId: "pro_monthly",
      storeProductId: "com.example.pro.monthly",
      placementId: nil,
      name: "Pro Monthly",
      description: "Full access",
      price: "$9.99",
      period: .month,
      periodCount: 1,
      productType: .autoRenewable
    )
    var bridge: NuxiePurchaseDelegateBridge!
    bridge = NuxiePurchaseDelegateBridge { name, payload in
      XCTAssertEqual(name, "purchase")
      XCTAssertTrue(JSONSerialization.isValidJSONObject(payload))
      let wireProduct = payload["product"] as? [String: Any]
      XCTAssertTrue(wireProduct?["placementId"] is NSNull)
      let id = payload["requestId"] as! String
      bridge.completePurchase(requestId: id, payload: ["type": "purchased"])
    }
    let result = await bridge.purchase(product: product)
    guard case .purchased = result else { return XCTFail("Expected purchased result") }
  }

  func testFeatureAccessAndSpendResultWireMappings() {
    let ends = Date(timeIntervalSince1970: 1_800_000_000.5)
    let staleAt = Date(timeIntervalSince1970: 1_799_000_000.25)
    let access = FeatureAccess(
      featureId: "energy",
      allowed: true,
      isMetered: true,
      unlimited: false,
      balance: 7,
      ends: ends,
      staleAt: staleAt
    )
    let accessWire = featureAccessDictionary(access)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(accessWire))
    XCTAssertEqual(accessWire["featureId"] as? String, "energy")
    XCTAssertEqual(accessWire["allowed"] as? Bool, true)
    XCTAssertEqual(accessWire["isMetered"] as? Bool, true)
    XCTAssertEqual(accessWire["unlimited"] as? Bool, false)
    XCTAssertEqual(accessWire["balance"] as? Int, 7)
    XCTAssertEqual(accessWire["endsAtMs"] as? Int64, 1_800_000_000_500)
    XCTAssertEqual(accessWire["staleAtMs"] as? Int64, 1_799_000_000_250)

    let spend = SpendResult(
      featureId: "energy",
      operation: "op-1",
      amount: 2,
      spent: true,
      reason: nil,
      balance: 5,
      unlimited: false
    )
    let spendWire = spendResultDictionary(spend)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(spendWire))
    XCTAssertEqual(spendWire["featureId"] as? String, "energy")
    XCTAssertEqual(spendWire["operation"] as? String, "op-1")
    XCTAssertEqual(spendWire["amount"] as? Int, 2)
    XCTAssertEqual(spendWire["spent"] as? Bool, true)
    XCTAssertTrue(spendWire["reason"] is NSNull)
    XCTAssertEqual(spendWire["balance"] as? Int, 5)
    XCTAssertEqual(spendWire["unlimited"] as? Bool, false)
  }

  @MainActor func testDelegateEmitsAppActionWithoutJourneyId() {
    var captured: (String, [String: Any])?
    let delegate = NuxieDelegateBridge { name, payload in
      captured = (name, payload)
    }
    let action = AppAction(
      name: "open_shop",
      payload: ["tab": .string("gems"), "count": .int(3)],
      experience: ExperienceRef(experienceId: "exp_1", experienceVersion: "ver_2")
    )
    delegate.nuxie(NuxieSDK.shared, didRequestAppAction: action)
    XCTAssertEqual(captured?.0, "appAction")
    let payload = captured?.1
    XCTAssertEqual(payload?["name"] as? String, "open_shop")
    let experience = payload?["experience"] as? [String: Any]
    XCTAssertEqual(experience?["experienceId"] as? String, "exp_1")
    XCTAssertEqual(experience?["experienceVersion"] as? String, "ver_2")
    XCTAssertNil(experience?["journeyId"])
  }

  @MainActor func testDelegateEmitsWebClaimRedeemedAndFailed() {
    var events: [(String, [String: Any])] = []
    let delegate = NuxieDelegateBridge { name, payload in
      events.append((name, payload))
    }
    let redemption = WebClaimRedemptionResult(
      status: "redeemed",
      outcome: "same_person",
      kind: "web_session_return",
      personId: "p1",
      entitlements: ["pro": true],
      customerProperties: ["tier": .string("pro"), "flags": .array([.bool(true), .null])],
      authoredExperienceId: "auth_paywall",
      returnRoute: "thanks",
      returnParams: ["plan": "annual"],
      returnMode: .replace,
      persistedState: ["step": .int(3), "nested": .object(["done": .bool(true)])],
      sessionId: "wss_1",
      cancelled: false
    )
    delegate.nuxie(NuxieSDK.shared, didRedeemWebClaim: redemption)

    let err = WebFunnelError(
      code: "claim_expired",
      message: "Claim expired",
      statusCode: 410,
      manageURL: URL(string: "https://demo.nuxie.app/manage"),
      retryAfter: 2.5,
      isRetryable: false
    )
    delegate.nuxie(NuxieSDK.shared, didFailWebClaim: err)

    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events[0].0, "webClaimRedeemed")
    XCTAssertTrue(JSONSerialization.isValidJSONObject(events[0].1))
    XCTAssertEqual(events[0].1["isWebSessionReturn"] as? Bool, true)
    XCTAssertEqual(events[0].1["sessionId"] as? String, "wss_1")
    XCTAssertEqual(events[0].1["authoredExperienceId"] as? String, "auth_paywall")
    XCTAssertEqual(events[0].1["returnRoute"] as? String, "thanks")
    XCTAssertEqual(events[0].1["returnMode"] as? String, "replace")
    XCTAssertEqual(events[0].1["cancelled"] as? Bool, false)
    XCTAssertNotNil(events[0].1["identityGeneration"] as? String)

    XCTAssertEqual(events[1].0, "webClaimFailed")
    XCTAssertTrue(JSONSerialization.isValidJSONObject(events[1].1))
    XCTAssertEqual(events[1].1["code"] as? String, "claim_expired")
    XCTAssertEqual(events[1].1["isWebFunnelError"] as? Bool, true)
    XCTAssertEqual(events[1].1["statusCode"] as? Int, 410)
    XCTAssertEqual(events[1].1["manageUrl"] as? String, "https://demo.nuxie.app/manage")
    XCTAssertEqual(events[1].1["retryAfterMs"] as? Int64, 2500)
    XCTAssertEqual(events[1].1["isRetryable"] as? Bool, false)
    XCTAssertNotNil(events[1].1["identityGeneration"] as? String)

    XCTAssertEqual(webClaimRedemptionFromDeepLink(.webClaim(redemption))?.sessionId, "wss_1")
    XCTAssertNil(
      webClaimRedemptionFromDeepLink(
        .previewSession(PreviewSessionInfo(sessionId: "prev_1", expiresAt: Date(timeIntervalSince1970: 1_800_000_600.0)))
      )
    )
    XCTAssertNil(webClaimRedemptionFromDeepLink(nil))
  }

  func testWebSessionModelsAndRequestParsing() throws {
    let session = WebSession(
      sessionId: "wss_42",
      sessionUrl: URL(string: "https://demo.nuxie.app/s/wss_42")!,
      expiresAt: Date(timeIntervalSince1970: 1_800_000_600.0),
      precreatedStripeSessionId: "cs_live_1"
    )
    let sessionWire = webSessionDictionary(session)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(sessionWire))
    XCTAssertEqual(sessionWire["sessionId"] as? String, "wss_42")
    XCTAssertEqual(sessionWire["sessionUrl"] as? String, "https://demo.nuxie.app/s/wss_42")
    XCTAssertEqual(sessionWire["expiresAtMs"] as? Int64, 1_800_000_600_000)
    XCTAssertEqual(sessionWire["precreatedStripeSessionId"] as? String, "cs_live_1")

    let status = WebSessionStatus(
      sessionId: "wss_42",
      status: .completed,
      authoredExperienceId: "auth_paywall",
      targetRoute: "checkout",
      returnRoute: "welcome",
      returnParams: ["tier": "pro"],
      returnMode: .go,
      persistedState: ["step": .int(4), "cleared": .null],
      claimToken: "tok_99",
      completedAt: Date(timeIntervalSince1970: 1_800_000_300.0),
      expiresAt: Date(timeIntervalSince1970: 1_800_000_600.0)
    )
    let statusWire = webSessionStatusDictionary(status)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(statusWire))
    XCTAssertEqual(statusWire["sessionId"] as? String, "wss_42")
    XCTAssertEqual(statusWire["status"] as? String, "completed")
    XCTAssertEqual(statusWire["authoredExperienceId"] as? String, "auth_paywall")
    XCTAssertEqual(statusWire["targetRoute"] as? String, "checkout")
    XCTAssertEqual(statusWire["returnRoute"] as? String, "welcome")
    XCTAssertEqual(statusWire["returnMode"] as? String, "go")
    XCTAssertEqual(statusWire["claimToken"] as? String, "tok_99")
    XCTAssertEqual(statusWire["completedAtMs"] as? Int64, 1_800_000_300_000)
    XCTAssertEqual(statusWire["expiresAtMs"] as? Int64, 1_800_000_600_000)
    let persisted = try XCTUnwrap(statusWire["persistedState"] as? [String: Any])
    XCTAssertEqual(persisted["step"] as? Int, 4)
    XCTAssertTrue(persisted["cleared"] is NSNull)

    let parsed = try parseWebSessionRequest([
      "authoredExperienceId": "auth_paywall",
      "experienceVersionId": "ver_3",
      "targetRoute": "checkout",
      "targetParams": ["plan": "annual"],
      "targetQuery": "coupon=SAVE",
      "persistedState": [
        "step": 2,
        "ratio": 1.5,
        "ok": true,
        "empty": NSNull(),
        "items": ["a", 3],
      ],
      "productId": "price_yearly",
      "locale": "en-US",
      "customerEmail": "alice@example.com",
    ])
    XCTAssertEqual(parsed.authoredExperienceId, "auth_paywall")
    XCTAssertEqual(parsed.experienceVersionId, "ver_3")
    XCTAssertEqual(parsed.targetRoute, "checkout")
    XCTAssertEqual(parsed.targetParams, ["plan": "annual"])
    XCTAssertEqual(parsed.targetQuery, "coupon=SAVE")
    XCTAssertEqual(parsed.persistedState?["step"], .int(2))
    XCTAssertEqual(parsed.persistedState?["ratio"], .double(1.5))
    XCTAssertEqual(parsed.persistedState?["ok"], .bool(true))
    XCTAssertEqual(parsed.persistedState?["empty"], .null)
    XCTAssertEqual(parsed.persistedState?["items"], .array([.string("a"), .int(3)]))
    XCTAssertEqual(parsed.productId, "price_yearly")
    XCTAssertEqual(parsed.locale, "en-US")
    XCTAssertEqual(parsed.customerEmail, "alice@example.com")

    let productOnly = try parseWebSessionRequest(["productId": "price_yearly"])
    XCTAssertNil(productOnly.targetRoute)
    XCTAssertEqual(productOnly.productId, "price_yearly")

    XCTAssertThrowsError(try parseWebSessionRequest([:]))
    XCTAssertThrowsError(try parseWebSessionRequest(["targetRoute": "checkout"]))
    XCTAssertThrowsError(try parseWebSessionRequest(["productId": "p1", "targetParams": ["plan": 123]]))

    func nestedState(_ levels: Int) -> [String: Any] {
      var current: Any = "leaf"
      for _ in 0..<levels {
        current = ["n": current]
      }
      return current as! [String: Any]
    }
    XCTAssertNoThrow(try parseWebSessionRequest(["productId": "p1", "persistedState": nestedState(20)]))
    XCTAssertNoThrow(try parseWebSessionRequest(["productId": "p1", "persistedState": nestedState(32)]))
    XCTAssertThrowsError(try parseWebSessionRequest(["productId": "p1", "persistedState": nestedState(33)]))
  }
}
