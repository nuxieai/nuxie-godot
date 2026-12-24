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

  func nuxie(_ sdk: NuxieSDK, didFailWebClaim error: WebFunnelError) {
    var payload = webFunnelErrorDictionary(error)
    payload["identityGeneration"] = String(sdk.features.snapshot.identityGeneration)
    emit("webClaimFailed", payload)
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

func webFunnelErrorDictionary(_ error: WebFunnelError) -> [String: Any] {
  var payload: [String: Any] = [
    "isWebFunnelError": true,
    "code": error.code,
    "message": error.message,
    "isRetryable": error.isRetryable,
  ]
  if let statusCode = error.statusCode { payload["statusCode"] = statusCode }
  if let manageURL = error.manageURL { payload["manageUrl"] = manageURL.absoluteString }
  if let retryAfter = error.retryAfter {
    let ms = (retryAfter * 1_000.0).rounded()
    if ms.isFinite && ms >= 0 && ms < Double(Int64.max) {
      payload["retryAfterMs"] = Int64(ms)
    }
  }
  return payload
}

func webJSONValueToAny(_ value: WebJSONValue) -> Any {
  switch value {
  case .null: return NSNull()
  case .bool(let flag): return flag
  case .int(let num): return num
  case .double(let num): return num.isFinite ? num : NSNull()
  case .string(let text): return text
  case .array(let items): return items.map(webJSONValueToAny)
  case .object(let entries): return entries.mapValues(webJSONValueToAny)
  }
}

func webClaimRedemptionFromDeepLink(_ result: NuxieDeepLinkResult?) -> WebClaimRedemptionResult? {
  guard let result else { return nil }
  switch result {
  case .webClaim(let redemption):
    return redemption
  case .previewSession:
    return nil
  }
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
    "isWebSessionReturn": result.isWebSessionReturn,
    "personId": nuxieNullable(result.personId),
    "verifiedEmail": nuxieNullable(result.verifiedEmail),
    "stripeCustomerId": nuxieNullable(result.stripeCustomerId),
    "entitlements": result.entitlements,
    "features": features,
    "customerProperties": result.customerProperties.mapValues(webJSONValueToAny),
    "webContext": nuxieNullable(webContext),
    "authoredExperienceId": nuxieNullable(result.authoredExperienceId),
    "returnRoute": nuxieNullable(result.returnRoute),
    "returnParams": nuxieNullable(result.returnParams),
    "returnMode": nuxieNullable(result.returnMode?.rawValue),
    "persistedState": nuxieNullable(result.persistedState?.mapValues(webJSONValueToAny)),
    "sessionId": nuxieNullable(result.sessionId),
    "cancelled": result.cancelled,
  ]
}

func webSessionDictionary(_ session: WebSession) -> [String: Any] {
  [
    "sessionId": session.sessionId,
    "sessionUrl": session.sessionUrl.absoluteString,
    "expiresAtMs": Int64((session.expiresAt.timeIntervalSince1970 * 1_000.0).rounded()),
    "precreatedStripeSessionId": nuxieNullable(session.precreatedStripeSessionId),
  ]
}

func webSessionStatusDictionary(_ status: WebSessionStatus) -> [String: Any] {
  [
    "sessionId": status.sessionId,
    "status": status.status.rawValue,
    "authoredExperienceId": nuxieNullable(status.authoredExperienceId),
    "targetRoute": nuxieNullable(status.targetRoute),
    "returnRoute": nuxieNullable(status.returnRoute),
    "returnParams": nuxieNullable(status.returnParams),
    "returnMode": nuxieNullable(status.returnMode?.rawValue),
    "persistedState": nuxieNullable(status.persistedState?.mapValues(webJSONValueToAny)),
    "claimToken": nuxieNullable(status.claimToken),
    "completedAtMs": nuxieNullable(status.completedAt.map { Int64(($0.timeIntervalSince1970 * 1_000.0).rounded()) }),
    "expiresAtMs": Int64((status.expiresAt.timeIntervalSince1970 * 1_000.0).rounded()),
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
