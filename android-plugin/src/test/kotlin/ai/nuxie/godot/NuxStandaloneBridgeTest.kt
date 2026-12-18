package ai.nuxie.godot

import ai.nuxie.nux.NuxCachePolicy
import ai.nuxie.nux.NuxColorSchemeMode
import ai.nuxie.nux.NuxError
import ai.nuxie.nux.NuxExternResult
import ai.nuxie.nux.NuxFailureCode
import ai.nuxie.nux.NuxOutcome
import ai.nuxie.nux.NuxPresentationMode
import ai.nuxie.nux.NuxSource
import ai.nuxie.nux.NuxStoreError
import ai.nuxie.nux.NuxStoreOfferKind
import ai.nuxie.nux.NuxStorePurchaseStatus
import ai.nuxie.nux.NuxTrustPolicy
import ai.nuxie.nux.NuxValue
import ai.nuxie.nux.bridge.NuxBridgeEvent
import ai.nuxie.nux.bridge.NuxBridgeFailure
import ai.nuxie.nux.bridge.NuxBridgeWire
import ai.nuxie.nux.bridge.NuxStandaloneBridgeCore
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class NuxStandaloneBridgeTest {
  private companion object {
    const val RFC8032_PUBKEY = "nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="

    fun nestedListJson(depth: Int): String {
      var current = """{"t":"null"}"""
      repeat(depth) {
        current = """{"t":"list","v":[$current]}"""
      }
      return current
    }
  }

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
      GodotNuxStandaloneBridge.errorCodeAndMessage(NuxBridgeFailure("noHostActivity", "no host")),
    )
  }

  @Test fun parsesAntiRollbackTrustDomainAndRejectsInlineOnlyFailClosed() {
    val trustDomainJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "$RFC8032_PUBKEY"}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": "com.example.cdn"
      }
    """.trimIndent()
    val trustDomainPolicy = NuxBridgeWire.parseTrustPolicyJson(trustDomainJson)
    assertTrue(trustDomainPolicy is NuxTrustPolicy.Signed)
    assertEquals("com.example.cdn", (trustDomainPolicy as NuxTrustPolicy.Signed).antiRollbackTrustDomain)

    val validSignedJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "$RFC8032_PUBKEY"}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true
      }
    """.trimIndent()
    val parsedPolicy = NuxBridgeWire.parseTrustPolicyJson(validSignedJson)
    assertTrue(parsedPolicy is NuxTrustPolicy.Signed)
    assertNull((parsedPolicy as NuxTrustPolicy.Signed).antiRollbackTrustDomain)

    val blankDomainJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "$RFC8032_PUBKEY"}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": "   "
      }
    """.trimIndent()
    assertThrows(NuxError.InvalidTrustPolicy::class.java) {
      NuxBridgeWire.parseTrustPolicyJson(blankDomainJson)
    }

    val nonStringDomainJson = """
      {
        "kind": "signed",
        "publicKeys": [{"key": "$RFC8032_PUBKEY"}],
        "bundleId": "com.example.welcome",
        "enforceMonotonicVersion": true,
        "antiRollbackTrustDomain": 12345
      }
    """.trimIndent()
    val nonStringErr = assertThrows(NuxBridgeFailure::class.java) {
      NuxBridgeWire.parseTrustPolicyJson(nonStringDomainJson)
    }
    assertEquals("invalidTrustPolicy", nonStringErr.code)

    val modeErr = assertThrows(NuxBridgeFailure::class.java) {
      NuxBridgeWire.parsePresentationMode("inline_only", allowInlineOnly = false)
    }
    assertEquals("unsupportedOperation", modeErr.code)
    assertEquals(NuxPresentationMode.AUTOMATIC, NuxBridgeWire.parsePresentationMode("automatic"))
    assertEquals(NuxPresentationMode.NATIVE_MODALS, NuxBridgeWire.parsePresentationMode("native_modals"))
  }

  @Test fun presentWithoutHostActivityFailsWithNoHostActivity() {
    val core = NuxStandaloneBridgeCore(
      contextProvider = { throw AssertionError("context unused before activity lookup") },
      activityProvider = { null },
      eventSink = { true },
      trackHandlerGeneration = true,
    )
    val err = assertThrows(NuxBridgeFailure::class.java) {
      core.present("""{"sessionId":"sess-1","source":{"kind":"app_bundle","name":"intro.nux"}}""")
    }
    assertEquals("noHostActivity", err.code)
  }

  @Test fun conformanceSourceTrustAndPolicyVectors() {
    val appBundle = NuxBridgeWire.parseSourceJson("""{"kind":"app_bundle","name":"intro.nux"}""")
    assertTrue(appBundle is NuxSource.Asset)

    val archive = NuxBridgeWire.parseSourceJson(
      """{"kind":"archive","path":"/var/mobile/nux/intro.nux","trust":{"kind":"signed","publicKeys":[{"key":"$RFC8032_PUBKEY"}],"bundleId":"com.example.onboarding"}}""",
    )
    assertTrue(archive is NuxSource.Archive)

    val directory = NuxBridgeWire.parseSourceJson(
      """{"kind":"directory","path":"/var/mobile/nux/intro","trust":{"kind":"development"}}""",
    )
    assertTrue(directory is NuxSource.Directory)

    val remoteSigned = NuxBridgeWire.parseSourceJson(
      """
      {
        "kind": "remote",
        "url": "https://cdn.example.com/bundles/intro.nux",
        "trust": {
          "kind": "signed",
          "publicKeys": [{"id": "rfc8032-v1", "key": "$RFC8032_PUBKEY"}],
          "bundleId": "com.example.onboarding",
          "minimumVersion": 2,
          "enforceExpiration": true,
          "clockSkewToleranceMs": 300000,
          "enforceMonotonicVersion": true,
          "antiRollbackTrustDomain": "com.example.prod.v1",
          "watermarkStoragePath": "/tmp/nux/anti-rollback.json"
        },
        "cachePolicy": "cache_first_then_refresh"
      }
      """.trimIndent(),
    ) as NuxSource.Remote
    assertEquals(NuxCachePolicy.CACHE_FIRST_THEN_REFRESH, remoteSigned.cachePolicy)
    val signedTrust = remoteSigned.trust as NuxTrustPolicy.Signed
    assertEquals("com.example.prod.v1", signedTrust.antiRollbackTrustDomain)
    assertEquals(2L, signedTrust.minimumVersion)

    val remoteUnsigned = NuxBridgeWire.parseSourceJson(
      """{"kind":"remote","url":"https://cdn.example.com/bundles/preview.nux","trust":{"kind":"unsigned_remote_unsafe"},"cachePolicy":"network_first_with_fallback"}""",
    ) as NuxSource.Remote
    assertEquals(NuxCachePolicy.NETWORK_FIRST_WITH_FALLBACK, remoteUnsigned.cachePolicy)
    assertEquals(NuxTrustPolicy.UnsignedRemoteUnsafe, remoteUnsigned.trust)

    val remoteLoopback = NuxBridgeWire.parseSourceJson(
      """{"kind":"remote","url":"http://127.0.0.1:4173/intro.nux","trust":{"kind":"development","allowLoopbackHttp":false},"cachePolicy":"cache_only"}""",
    ) as NuxSource.Remote
    assertEquals(NuxCachePolicy.CACHE_ONLY, remoteLoopback.cachePolicy)
    assertFalse((remoteLoopback.trust as NuxTrustPolicy.Development).allowLoopbackHttp)

    val invalidSources = listOf(
      """{"name":"intro.nux"}""" to "invalidArgument",
      """{"kind":"data","bytes":"UEsDBAoAAAAAAA=="}""" to "invalidArgument",
      """{"kind":"app_bundle","name":""}""" to "invalidArgument",
      """{"kind":"directory","path":"","trust":{"kind":"development"}}""" to "invalidArgument",
      """{"kind":"archive","path":"/tmp/intro.nux"}""" to "invalidTrustPolicy",
      """{"kind":"remote","url":"","trust":{"kind":"signed","publicKeys":[{"key":"$RFC8032_PUBKEY"}],"bundleId":"com.example.onboarding"}}""" to "invalidURL",
    )
    for ((wire, expectedCode) in invalidSources) {
      val err = assertThrows(Throwable::class.java) { NuxBridgeWire.parseSourceJson(wire) }
      assertEquals(expectedCode, GodotNuxStandaloneBridge.errorCodeAndMessage(err).first)
    }

    val invalidTrusts = listOf(
      """{}""" to "invalidTrustPolicy",
      """{"kind":"allow_anything"}""" to "invalidTrustPolicy",
      """{"kind":"signed","publicKeys":[],"bundleId":"com.example.app"}""" to "invalidTrustPolicy",
      """{"kind":"signed","publicKeys":[{"id":"bad","key":"not-a-valid-ed25519-key"}],"bundleId":"com.example.app"}""" to "invalidPublicKey",
      """{"kind":"signed","publicKeys":[{"key":"$RFC8032_PUBKEY"}],"bundleId":"   "}""" to "invalidTrustPolicy",
      """{"kind":"signed","publicKeys":[{"key":"$RFC8032_PUBKEY"}],"bundleId":"com.example.app","minimumVersion":0}""" to "invalidTrustPolicy",
    )
    for ((wire, expectedCode) in invalidTrusts) {
      val err = assertThrows(Throwable::class.java) { NuxBridgeWire.parseTrustPolicyJson(wire) }
      assertEquals(expectedCode, GodotNuxStandaloneBridge.errorCodeAndMessage(err).first)
    }

    for (invalidCache in listOf("", "cacheFirstThenRefresh", "no_cache")) {
      assertEquals("invalidArgument", assertThrows(NuxBridgeFailure::class.java) { NuxBridgeWire.parseCachePolicy(invalidCache) }.code)
    }
    for (invalidMode in listOf("", "inlineOnly", "fullscreen")) {
      assertEquals("invalidArgument", assertThrows(NuxBridgeFailure::class.java) { NuxBridgeWire.parsePresentationMode(invalidMode) }.code)
    }
    assertEquals(NuxColorSchemeMode.SYSTEM, NuxBridgeWire.parseColorScheme("system"))
    assertEquals(NuxColorSchemeMode.LIGHT, NuxBridgeWire.parseColorScheme("light"))
    assertEquals(NuxColorSchemeMode.DARK, NuxBridgeWire.parseColorScheme("dark"))
    for (invalidScheme in listOf("", "DARK", "auto")) {
      assertEquals("invalidArgument", assertThrows(NuxBridgeFailure::class.java) { NuxBridgeWire.parseColorScheme(invalidScheme) }.code)
    }
  }

  @Test fun roundTrips64BitTemporalValuesAndEnforcesBoolAndDepthGuards() {
    val largeMillis = 9_007_199_254_740_993L
    val negativeLargeMillis = -9_007_199_254_740_993L
    val encoded = NuxBridgeWire.encodeValueJson(NuxValue.MomentMillis(largeMillis), encodeTemporalAsString = true)
    val encodedObj = Json.parseToJsonElement(encoded).jsonObject
    assertEquals("moment_ms", encodedObj["t"]!!.jsonPrimitive.content)
    assertTrue(encodedObj["v"]!!.jsonPrimitive.isString)
    assertEquals("9007199254740993", encodedObj["v"]!!.jsonPrimitive.content)
    assertEquals(NuxValue.MomentMillis(largeMillis), NuxBridgeWire.parseValueJson(encoded))

    val encodedNeg = NuxBridgeWire.encodeValueJson(NuxValue.DurationMillis(negativeLargeMillis), encodeTemporalAsString = true)
    assertEquals(NuxValue.DurationMillis(negativeLargeMillis), NuxBridgeWire.parseValueJson(encodedNeg))

    val nested = NuxBridgeWire.parseValueJson(
      """{"t":"record","v":{"greeting":{"t":"string","v":"Hello Nuxie 🌍"},"scores":{"t":"list","v":[{"t":"number","v":-10},{"t":"number","v":99.5}]},"joinedAt":{"t":"moment_ms","v":1735689600000},"retryAfter":{"t":"duration_ms","v":-250}}}""",
    ) as NuxValue.Record
    assertEquals(NuxValue.StringValue("Hello Nuxie 🌍"), nested.fields["greeting"])
    assertEquals(NuxValue.MomentMillis(1_735_689_600_000L), nested.fields["joinedAt"])
    assertEquals(NuxValue.DurationMillis(-250L), nested.fields["retryAfter"])

    val invalidValues = listOf(
      """{"v":1}""",
      """{"t":"bytes","v":"AAAA"}""",
      """{"t":"number","v":true}""",
      """{"t":"duration_ms","v":true}""",
      """{"t":"moment_ms","v":false}""",
      """{"t":"bool","v":1}""",
      """{"t":"string","v":42}""",
      """{"t":"list","v":"not-a-list"}""",
      """{"t":"record","v":[]}""",
      nestedListJson(33),
    )
    for (invalid in invalidValues) {
      val err = assertThrows(NuxBridgeFailure::class.java) { NuxBridgeWire.parseValueJson(invalid) }
      assertEquals("invalidValue", err.code)
    }
  }

  @Test fun conformanceExternStoreAndEnvelopeVectors() {
    assertEquals(NuxExternResult.Ok(null), NuxBridgeWire.parseExternResultJson("""{"kind":"ok"}"""))
    assertEquals(
      NuxExternResult.Ok(NuxValue.DurationMillis(9_007_199_254_740_993L)),
      NuxBridgeWire.parseExternResultJson("""{"kind":"ok","value":{"t":"duration_ms","v":"9007199254740993"}}"""),
    )
    assertEquals(
      NuxExternResult.Fields(listOf(NuxValue.StringValue("alice"), NuxValue.Number(3.0))),
      NuxBridgeWire.parseExternResultJson("""{"kind":"fields","fields":[{"t":"string","v":"alice"},{"t":"number","v":3}]}"""),
    )
    assertEquals(
      NuxExternResult.Failure(NuxFailureCode.OFFLINE, "no_network", "Device is offline."),
      NuxBridgeWire.parseExternResultJson("""{"kind":"failure","code":"offline","reason":"no_network","message":"Device is offline."}"""),
    )
    assertEquals(
      NuxFailureCode.ERROR,
      (NuxBridgeWire.parseExternResultJson("""{"kind":"unexpected"}""") as NuxExternResult.Failure).code,
    )
    assertEquals(
      NuxFailureCode.SHAPE,
      (NuxBridgeWire.parseExternResultJson("""{"kind":"ok","value":{"t":"number","v":true}}""") as NuxExternResult.Failure).code,
    )
    assertEquals(
      NuxFailureCode.SHAPE,
      (NuxBridgeWire.parseExternResultJson("""{"kind":"fields"}""") as NuxExternResult.Failure).code,
    )

    val storeProduct = NuxBridgeWire.parseStoreProductResponseJson(
      """{"found":true,"product":{"id":"pro_annual","title":"Pro","price":"${'$'}9.99","period":"year","owned":true,"offer":{"kind":"pay_up_front","price":"${'$'}4.99","period":"month","units":6,"periods":1,"eligible":false}}}""",
    ).getOrThrow()
    assertEquals("pro_annual", storeProduct?.id)
    assertEquals(true, storeProduct?.owned)
    assertEquals(NuxStoreOfferKind.PAY_UP_FRONT, storeProduct?.offer?.kind)
    assertNull(NuxBridgeWire.parseStoreProductResponseJson("""{"found":false}""").getOrThrow())
    assertTrue(NuxBridgeWire.parseStoreProductResponseJson("""{"errorCode":"offline","errorMessage":"Offline"}""").exceptionOrNull() is NuxStoreError.Offline)
    assertTrue(NuxBridgeWire.parseStoreHasResponseJson("""{"owned":true}""").getOrThrow())
    assertTrue(NuxBridgeWire.parseStoreHasResponseJson("""{"errorCode":"timeout","errorMessage":"Timed out"}""").exceptionOrNull() is NuxStoreError.Timeout)

    assertEquals(NuxStorePurchaseStatus.COMPLETED, NuxBridgeWire.parseStorePurchaseStatus("completed"))
    assertEquals(NuxStorePurchaseStatus.CANCELED, NuxBridgeWire.parseStorePurchaseStatus("canceled"))
    assertEquals(NuxStorePurchaseStatus.PENDING, NuxBridgeWire.parseStorePurchaseStatus("pending"))
    assertEquals(NuxStorePurchaseStatus.FAILED, NuxBridgeWire.parseStorePurchaseStatus("cancelled"))
    assertEquals(NuxStorePurchaseStatus.FAILED, NuxBridgeWire.parseStorePurchaseStatus("deferred"))
    assertEquals(NuxStorePurchaseStatus.FAILED, NuxBridgeWire.parseStorePurchaseStatus(""))

    val externEvent = NuxBridgeEvent.ExternCall(
      sessionId = "sess-1",
      requestId = "req-source-1",
      kind = "source",
      name = "profile",
      args = mapOf("ttl" to NuxValue.DurationMillis(9_007_199_254_740_993L)),
      library = "acme/account",
      awaited = true,
      expiresAtMs = 1_735_689_630_000L,
      handlerGeneration = 3,
    )
    val envelope = Json.parseToJsonElement(externEvent.toEnvelopeJson(encodeTemporalAsString = true)).jsonObject
    assertTrue(envelope["standalone"]!!.jsonPrimitive.boolean)
    assertEquals("nuxExternCall", envelope["name"]!!.jsonPrimitive.content)
    val payload = envelope["payload"]!!.jsonObject
    assertEquals(3, payload["handlerGeneration"]!!.jsonPrimitive.int)
    val ttl = payload["arguments"]!!.jsonObject["ttl"]!!.jsonObject
    assertEquals("duration_ms", ttl["t"]!!.jsonPrimitive.content)
    assertTrue(ttl["v"]!!.jsonPrimitive.isString)
    assertEquals("9007199254740993", ttl["v"]!!.jsonPrimitive.content)

    val outcomeEnvelope = Json.parseToJsonElement(
      NuxBridgeEvent.Outcome("sess-3", NuxOutcome.Dismissed("user_closed")).toEnvelopeJson(encodeTemporalAsString = true),
    ).jsonObject
    assertTrue(outcomeEnvelope["standalone"]!!.jsonPrimitive.boolean)
    assertEquals("nuxOutcome", outcomeEnvelope["name"]!!.jsonPrimitive.content)
    assertEquals("dismissed", outcomeEnvelope["payload"]!!.jsonObject["kind"]!!.jsonPrimitive.content)
    assertEquals("user_closed", outcomeEnvelope["payload"]!!.jsonObject["reason"]!!.jsonPrimitive.content)
  }
}
