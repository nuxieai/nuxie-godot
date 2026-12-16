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
}
