package ai.nuxie.godot

import ai.nuxie.sdk.AppAction
import ai.nuxie.sdk.AppActionValue
import ai.nuxie.sdk.ExperienceRef
import ai.nuxie.sdk.Nuxie
import ai.nuxie.sdk.NuxieDeepLinkResult
import ai.nuxie.sdk.billing.RestoreResult
import ai.nuxie.sdk.features.FeatureAccess
import ai.nuxie.sdk.features.FeatureInfo
import ai.nuxie.sdk.features.SpendResult
import ai.nuxie.sdk.preview.PreviewPinMode
import ai.nuxie.sdk.preview.PreviewSession
import ai.nuxie.sdk.webfunnel.WebClaimContext
import ai.nuxie.sdk.webfunnel.WebClaimFeatureAccess
import ai.nuxie.sdk.webfunnel.WebClaimRedemptionResult
import ai.nuxie.sdk.webfunnel.WebReturnMode
import ai.nuxie.sdk.webfunnel.WebSession
import ai.nuxie.sdk.webfunnel.WebSessionLifecycleStatus
import ai.nuxie.sdk.webfunnel.WebSessionStatus
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.*
import org.junit.Test

class BridgeContractsTest {
  @Test fun missingControllerReplyTimesOut() = runBlocking {
    val bridge = NuxiePurchaseDelegateBridge({ _, _ -> }, timeoutMs = 10)
    assertTrue(bridge.restorePurchases() is RestoreResult.Failed)
  }

  @Test fun completionUsesMatchingIdAndSettlesOnlyOnce() = runBlocking {
    lateinit var bridge: NuxiePurchaseDelegateBridge
    bridge = NuxiePurchaseDelegateBridge({ name, payload ->
      assertEquals("restore", name)
      val id = payload["requestId"] as String
      bridge.completeRestore("wrong-id", mapOf("type" to "failed"))
      bridge.completeRestore(id, mapOf("type" to "restored"))
      bridge.completeRestore(id, mapOf("type" to "failed"))
    })
    assertEquals(RestoreResult.Restored, bridge.restorePurchases())
  }

  @Test fun shutdownSettlesOutstandingControllerRequests() = runBlocking {
    lateinit var bridge: NuxiePurchaseDelegateBridge
    bridge = NuxiePurchaseDelegateBridge({ _, _ -> bridge.cancelPending("shutdown") })
    assertTrue(bridge.restorePurchases() is RestoreResult.Failed)
  }

  @Test fun syncFeatureAccessSpendResultAndAppActionWireMappingsMatchContract() {
    assertEquals("0.15.0", Nuxie.version)

    val access = FeatureAccess(
      featureId = "energy",
      allowed = true,
      isMetered = true,
      unlimited = false,
      balance = 7,
      endsAtMillis = 1_800_000_000_500L,
      staleAtMillis = 1_799_000_000_250L,
    )
    assertEquals(
      mapOf(
        "featureId" to "energy",
        "allowed" to true,
        "isMetered" to true,
        "unlimited" to false,
        "balance" to 7,
        "endsAtMs" to 1_800_000_000_500L,
        "staleAtMs" to 1_799_000_000_250L,
      ),
      access.toWire(),
    )

    val snapshot = FeatureInfo.Snapshot(
      all = mapOf("energy" to access),
      state = FeatureInfo.State.Ready,
      identityGeneration = 2L,
      revision = 5L,
    )
    val snapshotWire = snapshot.toWire()
    assertEquals("2", snapshotWire["identityGeneration"])
    assertEquals("5", snapshotWire["revision"])
    assertEquals("ready", snapshotWire["state"])

    val spend = SpendResult(
      featureId = "energy",
      operation = "op-1",
      amount = 2,
      spent = true,
      reason = null,
      balance = 5,
      unlimited = false,
    )
    assertEquals(
      mapOf(
        "featureId" to "energy",
        "operation" to "op-1",
        "amount" to 2,
        "spent" to true,
        "reason" to null,
        "balance" to 5,
        "unlimited" to false,
      ),
      spend.toWire(),
    )

    val action = AppAction(
      name = "open_shop",
      payload = mapOf("tab" to AppActionValue.String("gems"), "count" to AppActionValue.Int(3L)),
      experience = ExperienceRef(experienceId = "exp_1", experienceVersion = "ver_2"),
    )
    assertEquals(
      mapOf(
        "name" to "open_shop",
        "payload" to mapOf("tab" to "gems", "count" to 3L),
        "experience" to mapOf("experienceId" to "exp_1", "experienceVersion" to "ver_2"),
      ),
      action.toWire(),
    )
  }

  @Test fun webSurfaceSessionAndClaimWireMappingsRoundTrip() {
    val claim = WebClaimRedemptionResult(
      status = "redeemed",
      outcome = "same_person",
      kind = "web_session_return",
      personId = "p1",
      verifiedEmail = "alice@example.com",
      stripeCustomerId = "cus_1",
      entitlements = mapOf("pro" to true),
      features = mapOf("pro" to WebClaimFeatureAccess(active = true, unlimited = true, balance = null, endsAtMillis = 1_800_000_000_000L)),
      customerProperties = mapOf("goal" to "focus", "cleared" to null, "steps" to listOf(1, 2)),
      webContext = WebClaimContext(
        experienceId = "exp_1",
        productId = "prod_1",
        returnScreen = "welcome",
        quizAnswers = mapOf("goal" to AppActionValue.String("focus")),
        attribution = mapOf("utm_source" to "meta"),
        values = mapOf("plan" to AppActionValue.String("annual")),
      ),
      authoredExperienceId = "auth_paywall",
      returnRoute = "thanks",
      returnParams = mapOf("plan" to "annual"),
      returnMode = WebReturnMode.REPLACE,
      persistedState = mapOf("step" to 3, "nested" to mapOf("ok" to true), "cleared" to null),
      sessionId = "wss_42",
      cancelled = false,
    )
    val claimWire = claim.toWire()
    assertEquals(true, claimWire["isWebSessionReturn"])
    assertEquals("wss_42", claimWire["sessionId"])
    assertEquals("auth_paywall", claimWire["authoredExperienceId"])
    assertEquals("thanks", claimWire["returnRoute"])
    assertEquals(mapOf("plan" to "annual"), claimWire["returnParams"])
    assertEquals("replace", claimWire["returnMode"])
    assertEquals(false, claimWire["cancelled"])

    assertEquals(claim, NuxieDeepLinkResult.WebClaim(claim).webClaimOrNull())
    val preview = PreviewSession(
      sessionId = "prev_1",
      draftId = null,
      draftName = null,
      draftSlug = null,
      targetReleaseId = null,
      pinMode = PreviewPinMode.FOLLOW_HEAD,
      buildId = null,
      stateGeneration = 1,
      clockOffsetSecs = 0L,
      expiresAtMillis = 1_800_000_600_000L,
      initialExperienceId = null,
      lastPushedExperienceId = null,
      pushSeq = 0,
      deviceName = null,
    )
    assertNull(NuxieDeepLinkResult.Preview(preview).webClaimOrNull())
    assertNull((null as NuxieDeepLinkResult?).webClaimOrNull())

    val claimJson = Json.parseToJsonElement(claimWire.toWireJsonString()) as JsonObject
    val persistedJson = claimJson["persistedState"] as JsonObject
    assertEquals(JsonNull, persistedJson["cleared"])
    val emptyEnvelope = Json.parseToJsonElement(mapOf("result" to null).toWireJsonString()) as JsonObject
    assertTrue(emptyEnvelope.containsKey("result"))
    assertEquals(JsonNull, emptyEnvelope["result"])

    val session = WebSession(
      sessionId = "wss_42",
      sessionUrl = "https://demo.nuxie.app/s/wss_42",
      expiresAtMillis = 1_800_000_600_000L,
      precreatedStripeSessionId = "cs_test_1",
    )
    assertEquals(
      mapOf(
        "sessionId" to "wss_42",
        "sessionUrl" to "https://demo.nuxie.app/s/wss_42",
        "expiresAtMs" to 1_800_000_600_000L,
        "precreatedStripeSessionId" to "cs_test_1",
      ),
      session.toWire(),
    )

    val status = WebSessionStatus(
      sessionId = "wss_42",
      status = WebSessionLifecycleStatus.COMPLETED,
      authoredExperienceId = "auth_paywall",
      targetRoute = "checkout",
      returnRoute = "thanks",
      returnParams = mapOf("tier" to "pro"),
      returnMode = WebReturnMode.GO,
      persistedState = mapOf("step" to 4, "cleared" to null),
      claimToken = "tok_reconcile",
      completedAtMillis = 1_800_000_300_000L,
      expiresAtMillis = 1_800_000_600_000L,
    )
    val statusWire = status.toWire()
    assertEquals("wss_42", statusWire["sessionId"])
    assertEquals("completed", statusWire["status"])
    assertEquals("auth_paywall", statusWire["authoredExperienceId"])
    assertEquals("checkout", statusWire["targetRoute"])
    assertEquals("thanks", statusWire["returnRoute"])
    assertEquals(mapOf("tier" to "pro"), statusWire["returnParams"])
    assertEquals("go", statusWire["returnMode"])
    assertEquals("tok_reconcile", statusWire["claimToken"])
    assertEquals(1_800_000_300_000L, statusWire["completedAtMs"])
    assertEquals(1_800_000_600_000L, statusWire["expiresAtMs"])
  }

  @Test fun parsesAndValidatesWebSessionRequestJson() {
    val parsed = parseWebSessionRequestJson(
      """
      {
        "authoredExperienceId": "auth_paywall",
        "experienceVersionId": "ver_2",
        "targetRoute": "checkout",
        "targetParams": {"plan": "annual"},
        "targetQuery": "coupon=SAVE20",
        "persistedState": {"step": 2, "ratio": 1.5, "ok": true, "empty": null, "items": ["a", 3]},
        "productId": "price_yearly",
        "locale": "en-US",
        "customerEmail": "alice@example.com"
      }
      """.trimIndent(),
    )
    assertEquals("auth_paywall", parsed.authoredExperienceId)
    assertEquals("ver_2", parsed.experienceVersionId)
    assertEquals("checkout", parsed.targetRoute)
    assertEquals(mapOf("plan" to "annual"), parsed.targetParams)
    assertEquals("coupon=SAVE20", parsed.targetQuery)
    assertEquals(2L, parsed.persistedState?.get("step"))
    assertEquals(1.5, parsed.persistedState?.get("ratio"))
    assertEquals(true, parsed.persistedState?.get("ok"))
    assertNull(parsed.persistedState?.get("empty"))
    assertEquals(listOf("a", 3L), parsed.persistedState?.get("items"))
    assertEquals("price_yearly", parsed.productId)
    assertEquals("en-US", parsed.locale)
    assertEquals("alice@example.com", parsed.customerEmail)

    val productOnly = parseWebSessionRequestJson("""{"productId":"price_yearly"}""")
    assertNull(productOnly.targetRoute)
    assertEquals("price_yearly", productOnly.productId)

    val emptyErr = assertThrows(BridgeFailure::class.java) { parseWebSessionRequestJson("{}") }
    assertEquals("invalidArgument", emptyErr.code)

    val missingExpErr = assertThrows(BridgeFailure::class.java) {
      parseWebSessionRequestJson("""{"targetRoute":"checkout"}""")
    }
    assertEquals("invalidArgument", missingExpErr.code)

    val badParamsErr = assertThrows(BridgeFailure::class.java) {
      parseWebSessionRequestJson("""{"productId":"price_yearly","targetParams":{"plan":123}}""")
    }
    assertEquals("invalidArgument", badParamsErr.code)

    fun nestedStateJson(levels: Int): String {
      val open = "{\"n\":".repeat(levels)
      val close = "}".repeat(levels)
      return """{"productId":"price_yearly","persistedState":$open"leaf"$close}"""
    }
    val nested20 = parseWebSessionRequestJson(nestedStateJson(20))
    assertNotNull(nested20.persistedState)
    val nested32 = parseWebSessionRequestJson(nestedStateJson(32))
    assertNotNull(nested32.persistedState)
    val tooDeepErr = assertThrows(BridgeFailure::class.java) {
      parseWebSessionRequestJson(nestedStateJson(33))
    }
    assertEquals("invalidArgument", tooDeepErr.code)
  }
}
