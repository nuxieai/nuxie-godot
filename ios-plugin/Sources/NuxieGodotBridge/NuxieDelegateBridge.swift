import Foundation

func nuxieNullable(_ value: Any?) -> Any {
  value ?? NSNull()
}

#if canImport(Nuxie)
import Nuxie

@MainActor
final class NuxieDelegateBridge: NuxieDelegate {
  private let emit: (String, [String: Any]) -> Void

  init(emit: @escaping (String, [String: Any]) -> Void) {
    self.emit = emit
  }

  func nuxie(_ sdk: NuxieSDK, didRequestAppAction action: AppAction) {
    emit(
      "appAction",
      [
        "name": action.name,
        "payload": nuxieNullable(action.payload?.mapValues(appActionValue)),
        "experience": [
          "experienceId": action.experience.experienceId,
          "experienceVersion": nuxieNullable(action.experience.experienceVersion),
        ],
      ]
    )
  }

  func nuxie(_ sdk: NuxieSDK, didRedeemWebClaim result: WebClaimRedemptionResult) {
    var payload = webClaimRedemptionDictionary(result)
    payload["identityGeneration"] = String(sdk.features.snapshot.identityGeneration)
    emit("webClaimRedeemed", payload)
  }
}

func featureAccessDictionary(_ access: FeatureAccess) -> [String: Any] {
  [
    "featureId": access.featureId,
    "allowed": access.allowed,
    "isMetered": access.isMetered,
    "unlimited": access.unlimited,
    "balance": nuxieNullable(access.balance),
    "endsAtMs": nuxieNullable(access.ends.map { Int64(($0.timeIntervalSince1970 * 1_000.0).rounded()) }),
    "staleAtMs": nuxieNullable(access.staleAt.map { Int64(($0.timeIntervalSince1970 * 1_000.0).rounded()) }),
  ]
}

func spendResultDictionary(_ result: SpendResult) -> [String: Any] {
  [
    "featureId": result.featureId,
    "operation": result.operation,
    "amount": result.amount,
    "spent": result.spent,
    "reason": nuxieNullable(result.reason),
    "balance": result.balance,
    "unlimited": result.unlimited,
  ]
}

func webClaimRedemptionDictionary(_ result: WebClaimRedemptionResult) -> [String: Any] {
  let features = result.features.mapValues { access -> [String: Any] in
    [
      "active": access.active,
      "unlimited": access.unlimited,
      "balance": nuxieNullable(access.balance),
      "endsAtMs": nuxieNullable(access.endsAt.map { Int64(($0.timeIntervalSince1970 * 1_000.0).rounded()) }),
    ]
  }
  let webContext: [String: Any]? = result.webContext.map { ctx in
    [
      "experienceId": nuxieNullable(ctx.experienceId),
      "productId": nuxieNullable(ctx.productId),
      "returnScreen": nuxieNullable(ctx.returnScreen),
      "quizAnswers": ctx.quizAnswers.mapValues(appActionValue),
      "attribution": ctx.attribution,
      "values": ctx.values.mapValues(appActionValue),
    ]
  }
  return [
    "status": result.status,
    "outcome": result.outcome,
    "kind": result.kind,
    "isBreakoutReturn": result.isBreakoutReturn,
    "personId": nuxieNullable(result.personId),
    "verifiedEmail": nuxieNullable(result.verifiedEmail),
    "stripeCustomerId": nuxieNullable(result.stripeCustomerId),
    "entitlements": result.entitlements,
    "features": features,
    "webContext": nuxieNullable(webContext),
    "breakoutId": nuxieNullable(result.breakoutId),
  ]
}

func webBreakoutSessionDictionary(_ session: WebBreakoutSession) -> [String: Any] {
  [
    "breakoutId": session.breakoutId,
    "entryUrl": session.entryURL.absoluteString,
    "expiresAtMs": Int64((session.expiresAt.timeIntervalSince1970 * 1_000.0).rounded()),
  ]
}

private func appActionValue(_ value: AppActionValue) -> Any {
  switch value {
  case .string(let value): value
  case .int(let value): value
  case .double(let value): value
  case .bool(let value): value
  @unknown default: NSNull()
  }
}
#endif
