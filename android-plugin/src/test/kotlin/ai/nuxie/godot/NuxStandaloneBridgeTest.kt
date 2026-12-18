package ai.nuxie.godot

import ai.nuxie.nux.NuxError
import ai.nuxie.nux.NuxExternResult
import ai.nuxie.nux.NuxPresentationMode
import ai.nuxie.nux.NuxTrustPolicy
import ai.nuxie.nux.NuxValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class NuxStandaloneBridgeTest {
  @Test fun mapsStandaloneErrorsToStableCodes() {
    assertEquals(
      "bundleNotFound",
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxError.BundleNotFound("missing")).first,
    )
    assertEquals(
      "rollbackRejected",
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxError.VersionRollback(2L, 1L)).first,
    )
    assertEquals(
      "noHostActivity" to "no host",
      GodotNuxStandaloneBridge.errorCodeAndMessage(GodotNuxBridgeFailure("noHostActivity", "no host")),
    )
  }

  @Test fun parsesAntiRollbackTrustDomainAndRejectsInlineOnlyFailClosed() {
    val trustDomainJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": "com.example.cdn"
      }
    """.trimIndent()
    val trustDomainPolicy = GodotNuxStandaloneBridge.parseTrustPolicy(
      GodotNuxStandaloneBridge.parseJsonObject(trustDomainJson, "trust"),
    )
    assertTrue(trustDomainPolicy is NuxTrustPolicy.Signed)
    assertEquals("com.example.cdn", (trustDomainPolicy as NuxTrustPolicy.Signed).antiRollbackTrustDomain)

    val validSignedJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true
      }
    """.trimIndent()
    val parsedPolicy = GodotNuxStandaloneBridge.parseTrustPolicy(GodotNuxStandaloneBridge.parseJsonObject(validSignedJson, "trust"))
    assertTrue(parsedPolicy is NuxTrustPolicy.Signed)
    assertEquals(null, (parsedPolicy as NuxTrustPolicy.Signed).antiRollbackTrustDomain)

    val blankDomainJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": "   "
      }
    """.trimIndent()
    assertThrows(NuxError.InvalidTrustPolicy::class.java) {
      GodotNuxStandaloneBridge.parseTrustPolicy(GodotNuxStandaloneBridge.parseJsonObject(blankDomainJson, "trust"))
    }

    val modeErr = assertThrows(GodotNuxBridgeFailure::class.java) {
      GodotNuxStandaloneBridge.parsePresentationMode("inline_only")
    }
    assertEquals("unsupportedOperation", modeErr.code)
    assertEquals(NuxPresentationMode.AUTOMATIC, GodotNuxStandaloneBridge.parsePresentationMode("automatic"))
    assertEquals(NuxPresentationMode.NATIVE_MODALS, GodotNuxStandaloneBridge.parsePresentationMode("native_modals"))
  }

  @Test fun roundTrips64BitTemporalValuesAndExternResults() {
    val largeMillis = 9_007_199_254_740_993L
    val encoded = GodotNuxStandaloneBridge.encodeValue(NuxValue.MomentMillis(largeMillis))
    val decoded = GodotNuxStandaloneBridge.parseValue(encoded, 0)
    assertEquals(NuxValue.MomentMillis(largeMillis), decoded)

    val okResult = GodotNuxStandaloneBridge.parseExternResult("""{"kind":"ok","value":{"t":"duration_ms","v":"9007199254740993"}}""")
    assertEquals(NuxExternResult.Ok(NuxValue.DurationMillis(largeMillis)), okResult)

    val storeProduct = GodotNuxStandaloneBridge.parseStoreProductResponse(
      """{"found":true,"product":{"id":"pro_annual","title":"Pro","price":"${'$'}9.99","period":"year","owned":true}}""",
    ).getOrThrow()
    assertEquals("pro_annual", storeProduct?.id)
    assertEquals(true, storeProduct?.owned)
  }
}
