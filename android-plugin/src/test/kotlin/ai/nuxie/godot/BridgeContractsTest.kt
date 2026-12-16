package ai.nuxie.godot

import ai.nuxie.sdk.AppAction
import ai.nuxie.sdk.AppActionValue
import ai.nuxie.sdk.ExperienceRef
import ai.nuxie.sdk.Nuxie
import ai.nuxie.sdk.billing.RestoreResult
import ai.nuxie.sdk.features.FeatureAccess
import ai.nuxie.sdk.features.FeatureInfo
import ai.nuxie.sdk.features.SpendResult
import kotlinx.coroutines.runBlocking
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
    assertEquals("0.11.0", Nuxie.version)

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
}
