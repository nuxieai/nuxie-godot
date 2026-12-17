package ai.nuxie.godot

import ai.nuxie.nux.NuxCachePolicy
import ai.nuxie.nux.NuxColorSchemeMode
import ai.nuxie.nux.NuxConfiguration
import ai.nuxie.nux.NuxDefaultAppAdapter
import ai.nuxie.nux.NuxError
import ai.nuxie.nux.NuxExternHandler
import ai.nuxie.nux.NuxExternKey
import ai.nuxie.nux.NuxExternResult
import ai.nuxie.nux.NuxFailureCode
import ai.nuxie.nux.NuxLoader
import ai.nuxie.nux.NuxOutcome
import ai.nuxie.nux.NuxPlayBillingAdapter
import ai.nuxie.nux.NuxPresentationHandle
import ai.nuxie.nux.NuxPresentationMode
import ai.nuxie.nux.NuxPresenter
import ai.nuxie.nux.NuxPublicKey
import ai.nuxie.nux.NuxSource
import ai.nuxie.nux.NuxStoreDelegate
import ai.nuxie.nux.NuxStoreError
import ai.nuxie.nux.NuxStoreOffer
import ai.nuxie.nux.NuxStoreOfferKind
import ai.nuxie.nux.NuxStoreProduct
import ai.nuxie.nux.NuxStorePurchaseStatus
import ai.nuxie.nux.NuxTrustPolicy
import ai.nuxie.nux.NuxValue
import android.app.Activity
import android.content.Context
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

internal class GodotNuxStandaloneBridge(
  private val applicationContext: Context,
  private val scope: CoroutineScope,
  private val activityProvider: () -> Activity?,
  private val emitMessage: (String) -> Unit,
) {
  private data class ActiveSession(
    val handle: NuxPresentationHandle,
    val useDefaultAppAdapter: Boolean,
    val storeMode: String,
  )

  private data class Pending<T>(
    val sessionId: String,
    val deferred: CompletableDeferred<T>,
  )

  private val loader = NuxLoader(applicationContext)
  private val sessions = ConcurrentHashMap<String, ActiveSession>()
  private val generationLock = Any()
  private val handlerGenerations = LinkedHashMap<String, Int>()
  private val canceledBeforePresent = LinkedHashSet<String>()
  private val pendingExterns = ConcurrentHashMap<String, Pending<NuxExternResult>>()
  private val pendingStoreProducts = ConcurrentHashMap<String, Pending<Result<NuxStoreProduct?>>>()
  private val pendingStoreHas = ConcurrentHashMap<String, Pending<Result<Boolean>>>()
  private val pendingStoreStatuses = ConcurrentHashMap<String, Pending<NuxStorePurchaseStatus>>()

  private fun setHandlerGeneration(sessionId: String, generation: Int) {
    synchronized(generationLock) {
      handlerGenerations.remove(sessionId)
      handlerGenerations[sessionId] = generation
      while (handlerGenerations.size > 64) {
        val oldest = handlerGenerations.entries.iterator().next().key
        handlerGenerations.remove(oldest)
      }
    }
  }

  private fun getHandlerGeneration(sessionId: String): Int = synchronized(generationLock) {
    handlerGenerations[sessionId] ?: 0
  }

  private fun consumeCanceledBeforePresent(sessionId: String): Boolean = synchronized(generationLock) {
    canceledBeforePresent.remove(sessionId)
  }

  private fun markCanceledBeforePresent(sessionId: String) {
    synchronized(generationLock) {
      canceledBeforePresent.remove(sessionId)
      canceledBeforePresent.add(sessionId)
      while (canceledBeforePresent.size > 64) {
        val oldest = canceledBeforePresent.iterator().next()
        canceledBeforePresent.remove(oldest)
      }
    }
  }

  private fun emitStandaloneEvent(name: String, payload: JsonObject) {
    val json = buildJsonObject {
      put("standalone", true)
      put("name", name)
      put("payload", payload)
    }.toString()
    scope.launch { emitMessage(json) }
  }

  suspend fun preload(sourceJson: String) {
    val source = parseSource(parseJsonObject(sourceJson, "source"))
    loader.load(source, applicationContext)
  }

  fun present(startPayloadJson: String) {
    val hostActivity = activityProvider()?.takeUnless { it.isFinishing || it.isDestroyed }
      ?: throw GodotNuxBridgeFailure("noHostActivity", "No active Android Activity is available to present Nux.")
    val parsed = parseSessionStart(parseJsonObject(startPayloadJson, "startPayload"))
    if (consumeCanceledBeforePresent(parsed.sessionId)) {
      throw GodotNuxBridgeFailure("cancelled", "Standalone presentation was cancelled before starting.")
    }
    setHandlerGeneration(parsed.sessionId, 0)
    val handle = NuxPresenter.present(
      activity = hostActivity,
      source = parsed.source,
      configuration = parsed.configuration,
    )
    if (!parsed.outcomeFired.get()) {
      sessions[parsed.sessionId] = ActiveSession(
        handle = handle,
        useDefaultAppAdapter = parsed.useDefaultAppAdapter,
        storeMode = parsed.storeMode,
      )
    }
  }

  fun updateResources(sessionId: String, resourcesJson: String) {
    sessions[sessionId]?.handle?.updateResources(parseValueMap(parseJsonObject(resourcesJson, "resources")))
  }

  fun setColorScheme(sessionId: String, colorScheme: String) {
    sessions[sessionId]?.handle?.setColorScheme(parseColorScheme(colorScheme))
  }

  fun updateHandlers(sessionId: String, handlersJson: String) {
    val obj = parseJsonObject(handlersJson, "handlers")
    val session = sessions[sessionId] ?: return
    val useDefaultAppAdapter = obj.optBoolean("useDefaultAppAdapter", session.useDefaultAppAdapter)
    val storeMode = obj.optString("storeMode", session.storeMode)
    if (storeMode != "default" && storeMode != "disabled" && storeMode != "custom") {
      throw GodotNuxBridgeFailure("invalidArgument", "Unknown storeMode '$storeMode'.")
    }
    if (useDefaultAppAdapter != session.useDefaultAppAdapter || storeMode != session.storeMode) {
      throw GodotNuxBridgeFailure(
        "unsupportedOperation",
        "Android modal Nux presentations do not support changing app or store adapters after start.",
      )
    }
    val orderedKeys = uniqueOrderedKeys(
      parseWireExternKeys(obj.optArray("sendKeys")),
      parseWireExternKeys(obj.optArray("sourceKeys")),
    )
    val nextGeneration = obj.optInt("handlerGeneration") ?: getHandlerGeneration(sessionId)
    setHandlerGeneration(sessionId, nextGeneration)
    session.handle.updateHandlers(
      makeExternHandlers(sessionId, "send", orderedKeys, nextGeneration),
      makeExternHandlers(sessionId, "source", orderedKeys, nextGeneration),
    )
  }

  suspend fun dismiss(sessionId: String, reason: String?) {
    val existing = sessions[sessionId]
    if (existing == null) {
      if (reason == "present_timeout" && sessionId.isNotEmpty()) {
        markCanceledBeforePresent(sessionId)
      }
      return
    }
    existing.handle.dismiss(reason)
    sessions.remove(sessionId)
    cancelPending(sessionId, reason ?: "dismissed")
  }

  fun completeExternCall(requestId: String, resultJson: String) {
    pendingExterns.remove(requestId)?.deferred?.complete(parseExternResult(resultJson))
  }

  fun completeStoreProduct(requestId: String, responseJson: String) {
    pendingStoreProducts.remove(requestId)?.deferred?.complete(parseStoreProductResponse(responseJson))
  }

  fun completeStoreHas(requestId: String, responseJson: String) {
    pendingStoreHas.remove(requestId)?.deferred?.complete(parseStoreHasResponse(responseJson))
  }

  fun completeStoreStatus(requestId: String, status: String) {
    pendingStoreStatuses.remove(requestId)?.deferred?.complete(parseStorePurchaseStatus(status))
  }

  fun cancelAll(reason: String) {
    // Release active session handles without calling handle.dismiss() so
    // persisted checkpoints survive scene exit / app quit.
    sessions.clear()
    synchronized(generationLock) {
      handlerGenerations.clear()
      canceledBeforePresent.clear()
    }
    pendingExterns.values.forEach {
      it.deferred.complete(NuxExternResult.Failure(NuxFailureCode.REFUSED, reason, "Godot bridge detached."))
    }
    pendingExterns.clear()
    pendingStoreProducts.values.forEach { it.deferred.complete(Result.failure(NuxStoreError.Other(reason))) }
    pendingStoreProducts.clear()
    pendingStoreHas.values.forEach { it.deferred.complete(Result.failure(NuxStoreError.Other(reason))) }
    pendingStoreHas.clear()
    pendingStoreStatuses.values.forEach { it.deferred.complete(NuxStorePurchaseStatus.FAILED) }
    pendingStoreStatuses.clear()
  }

  private fun cancelPending(sessionId: String, reason: String) {
    val eIter = pendingExterns.entries.iterator()
    while (eIter.hasNext()) {
      val entry = eIter.next()
      if (entry.value.sessionId == sessionId) {
        eIter.remove()
        entry.value.deferred.complete(NuxExternResult.Failure(NuxFailureCode.REFUSED, reason, "Standalone Nux session ended."))
      }
    }
    val pIter = pendingStoreProducts.entries.iterator()
    while (pIter.hasNext()) {
      val entry = pIter.next()
      if (entry.value.sessionId == sessionId) {
        pIter.remove()
        entry.value.deferred.complete(Result.failure(NuxStoreError.Other(reason)))
      }
    }
    val hIter = pendingStoreHas.entries.iterator()
    while (hIter.hasNext()) {
      val entry = hIter.next()
      if (entry.value.sessionId == sessionId) {
        hIter.remove()
        entry.value.deferred.complete(Result.failure(NuxStoreError.Other(reason)))
      }
    }
    val sIter = pendingStoreStatuses.entries.iterator()
    while (sIter.hasNext()) {
      val entry = sIter.next()
      if (entry.value.sessionId == sessionId) {
        sIter.remove()
        entry.value.deferred.complete(NuxStorePurchaseStatus.FAILED)
      }
    }
  }

  private suspend fun invokeExtern(
    sessionId: String,
    kind: String,
    key: NuxExternKey,
    arguments: Map<String, NuxValue>,
    generation: Int,
  ): NuxExternResult {
    val requestId = UUID.randomUUID().toString()
    val deferred = CompletableDeferred<NuxExternResult>()
    pendingExterns[requestId] = Pending(sessionId, deferred)
    val payload = buildJsonObject {
      put("requestId", requestId)
      put("sessionId", sessionId)
      put("kind", kind)
      put("name", key.name)
      put("awaited", kind == "source")
      put("handlerGeneration", generation)
      put("arguments", encodeValueMap(arguments))
      if (key.library != null) put("library", key.library)
      if (kind == "source") {
        put("expiresAtMs", System.currentTimeMillis() + 30_000L)
      }
    }
    emitStandaloneEvent("nuxExternCall", payload)
    return try {
      withTimeoutOrNull(30_000L) { deferred.await() }
        ?: NuxExternResult.Failure(NuxFailureCode.TIMEOUT, "extern_timeout", "Godot handler for ${key.displayName} timed out.")
    } finally {
      pendingExterns.remove(requestId)
    }
  }

  private suspend fun requestStoreProduct(sessionId: String, productId: String): NuxStoreProduct? {
    val requestId = UUID.randomUUID().toString()
    val generation = getHandlerGeneration(sessionId)
    val deferred = CompletableDeferred<Result<NuxStoreProduct?>>()
    pendingStoreProducts[requestId] = Pending(sessionId, deferred)
    emitStandaloneEvent(
      "nuxStoreRequest",
      buildJsonObject {
        put("requestId", requestId)
        put("sessionId", sessionId)
        put("operation", "product")
        put("productId", productId)
        put("handlerGeneration", generation)
        put("expiresAtMs", System.currentTimeMillis() + 30_000L)
      },
    )
    return try {
      (withTimeoutOrNull(30_000L) { deferred.await() } ?: Result.failure(NuxStoreError.Timeout())).getOrThrow()
    } finally {
      pendingStoreProducts.remove(requestId)
    }
  }

  private suspend fun requestStoreHas(sessionId: String, productId: String): Boolean {
    val requestId = UUID.randomUUID().toString()
    val generation = getHandlerGeneration(sessionId)
    val deferred = CompletableDeferred<Result<Boolean>>()
    pendingStoreHas[requestId] = Pending(sessionId, deferred)
    emitStandaloneEvent(
      "nuxStoreRequest",
      buildJsonObject {
        put("requestId", requestId)
        put("sessionId", sessionId)
        put("operation", "has")
        put("productId", productId)
        put("handlerGeneration", generation)
        put("expiresAtMs", System.currentTimeMillis() + 30_000L)
      },
    )
    return try {
      (withTimeoutOrNull(30_000L) { deferred.await() } ?: Result.failure(NuxStoreError.Timeout())).getOrThrow()
    } finally {
      pendingStoreHas.remove(requestId)
    }
  }

  private suspend fun requestStoreStatus(sessionId: String, operation: String, productId: String?): NuxStorePurchaseStatus {
    val requestId = UUID.randomUUID().toString()
    val generation = getHandlerGeneration(sessionId)
    val deferred = CompletableDeferred<NuxStorePurchaseStatus>()
    pendingStoreStatuses[requestId] = Pending(sessionId, deferred)
    val payload = buildJsonObject {
      put("requestId", requestId)
      put("sessionId", sessionId)
      put("operation", operation)
      put("handlerGeneration", generation)
      put("expiresAtMs", System.currentTimeMillis() + 120_000L)
      if (productId != null) put("productId", productId)
    }
    emitStandaloneEvent("nuxStoreRequest", payload)
    return try {
      withTimeoutOrNull(120_000L) { deferred.await() } ?: NuxStorePurchaseStatus.FAILED
    } finally {
      pendingStoreStatuses.remove(requestId)
    }
  }

  private data class ParsedSessionStart(
    val sessionId: String,
    val source: NuxSource,
    val configuration: NuxConfiguration,
    val useDefaultAppAdapter: Boolean,
    val storeMode: String,
    val outcomeFired: AtomicBoolean,
  )

  private fun parseSessionStart(payload: JsonObject): ParsedSessionStart {
    val sessionId = payload.optString("sessionId", "")
    if (sessionId.isEmpty()) throw GodotNuxBridgeFailure("invalidArgument", "Missing standalone sessionId.")
    val sourceObj = payload.optObject("source")
      ?: throw GodotNuxBridgeFailure("invalidArgument", "Missing standalone source.")
    val source = parseSource(sourceObj)
    val resources = payload.optObject("resources")?.let(::parseValueMap) ?: emptyMap()
    val startEvent = payload.optString("startEvent", "").takeIf { it.isNotEmpty() }
    val startArguments = payload.optObject("startArguments")?.let(::parseValueMap) ?: emptyMap()
    val presentationMode = parsePresentationMode(payload.optString("presentationMode", "automatic"))
    val colorScheme = parseColorScheme(payload.optString("colorScheme", "system"))
    val persistenceFile = payload.optString("persistencePath", "").takeIf { it.isNotEmpty() }?.let(::File)
    val useDefaultAppAdapter = payload.optBoolean("useDefaultAppAdapter", true)
    val storeMode = payload.optString("storeMode", "default")
    val orderedKeys = uniqueOrderedKeys(
      parseWireExternKeys(payload.optArray("sendKeys")),
      parseWireExternKeys(payload.optArray("sourceKeys")),
    )
    val outcomeFired = AtomicBoolean(false)

    val configuration = NuxConfiguration(
      resources = resources,
      startEvent = startEvent,
      startArguments = startArguments,
      presentationMode = presentationMode,
      colorScheme = colorScheme,
      persistenceFile = persistenceFile,
      loader = loader,
      app = if (useDefaultAppAdapter) NuxDefaultAppAdapter() else null,
      store = makeStoreDelegate(sessionId, storeMode),
      // Register the union of keys in both maps so native router fallback preserves call-site `awaited` polarity.
      sendHandlers = makeExternHandlers(sessionId, "send", orderedKeys, 0),
      sourceHandlers = makeExternHandlers(sessionId, "source", orderedKeys, 0),
      onOutcome = { outcome ->
        outcomeFired.set(true)
        sessions.remove(sessionId)
        cancelPending(sessionId, "session_ended")
        emitStandaloneEvent("nuxOutcome", encodeOutcomePayload(sessionId, outcome))
      },
    )
    return ParsedSessionStart(sessionId, source, configuration, useDefaultAppAdapter, storeMode, outcomeFired)
  }

  private fun makeExternHandlers(
    sessionId: String,
    kind: String,
    keys: List<NuxExternKey>,
    generation: Int,
  ): Map<NuxExternKey, NuxExternHandler> {
    val handlers = LinkedHashMap<NuxExternKey, NuxExternHandler>(keys.size)
    for (key in keys) handlers[key] = NuxExternHandler { args -> invokeExtern(sessionId, kind, key, args, generation) }
    return handlers
  }

  private fun makeStoreDelegate(sessionId: String, storeMode: String): NuxStoreDelegate? = when (storeMode) {
    "default" -> NuxPlayBillingAdapter()
    "disabled" -> null
    "custom" -> object : NuxStoreDelegate {
      override suspend fun product(id: String): NuxStoreProduct? = requestStoreProduct(sessionId, id)
      override suspend fun has(id: String): Boolean = requestStoreHas(sessionId, id)
      override suspend fun purchase(productId: String): NuxStorePurchaseStatus = requestStoreStatus(sessionId, "purchase", productId)
      override suspend fun restore(): NuxStorePurchaseStatus = requestStoreStatus(sessionId, "restore", null)
    }
    else -> throw GodotNuxBridgeFailure("invalidArgument", "Unknown storeMode '$storeMode'.")
  }

  companion object {
    internal fun parseJsonObject(raw: String, label: String): JsonObject =
      runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull()
        ?: throw GodotNuxBridgeFailure("invalidArgument", "Invalid standalone $label JSON object.")

    internal fun uniqueOrderedKeys(first: List<NuxExternKey>, second: List<NuxExternKey>): List<NuxExternKey> {
      val result = LinkedHashSet<NuxExternKey>(first.size + second.size)
      result.addAll(first)
      result.addAll(second)
      return result.toList()
    }

    internal fun parseSource(obj: JsonObject): NuxSource = when (val kind = obj.optString("kind", "")) {
      "app_bundle" -> {
        val name = obj.optString("name", "")
        if (name.isEmpty()) throw GodotNuxBridgeFailure("invalidArgument", "Missing app_bundle name.")
        NuxSource.Asset(assetPath = name, trust = NuxTrustPolicy.AppBundle)
      }
      "directory" -> {
        val path = obj.optString("path", "")
        if (path.isEmpty()) throw GodotNuxBridgeFailure("invalidArgument", "Missing directory path.")
        NuxSource.Directory(directory = File(path), trust = parseTrustPolicy(obj.optObject("trust")))
      }
      "archive" -> {
        val path = obj.optString("path", "")
        if (path.isEmpty()) throw GodotNuxBridgeFailure("invalidArgument", "Missing archive path.")
        NuxSource.Archive(file = File(path), trust = parseTrustPolicy(obj.optObject("trust")))
      }
      "remote" -> {
        val url = obj.optString("url", "")
        if (url.isEmpty()) throw GodotNuxBridgeFailure("invalidURL", "Missing remote NuxSource URL.")
        NuxSource.Remote(
          url = url,
          trust = parseTrustPolicy(obj.optObject("trust")),
          cachePolicy = parseCachePolicy(obj.optString("cachePolicy", "cache_first_then_refresh")),
        )
      }
      else -> throw GodotNuxBridgeFailure("invalidArgument", "Unsupported NuxSource kind '$kind'.")
    }

    internal fun parseTrustPolicy(obj: JsonObject?): NuxTrustPolicy = when (val kind = obj?.optString("kind", "") ?: "") {
      "app_bundle" -> NuxTrustPolicy.AppBundle
      "development" -> NuxTrustPolicy.Development(allowLoopbackHttp = obj!!.optBoolean("allowLoopbackHttp", true))
      "unsigned_remote_unsafe" -> NuxTrustPolicy.UnsignedRemoteUnsafe
      "signed" -> {
        val rawKeys = obj!!.optArray("publicKeys")
          ?: throw GodotNuxBridgeFailure("invalidTrustPolicy", "Signed policy requires publicKeys.")
        val keys = ArrayList<NuxPublicKey>(rawKeys.size)
        for (element in rawKeys) {
          val entry = element as? JsonObject
            ?: throw GodotNuxBridgeFailure("invalidTrustPolicy", "Signed policy publicKeys entry must be an object.")
          keys.add(NuxPublicKey.parse(entry.optString("key", ""), id = entry.optString("id", "").takeIf { it.isNotEmpty() }))
        }
        val bundleId = obj.optString("bundleId", "")
        val minimumVersion = obj.optLong("minimumVersion")
        val enforceMonotonic = obj.optBoolean("enforceMonotonicVersion", false)
        val trustDomain = obj.optString("antiRollbackTrustDomain", "").trim().takeIf { it.isNotEmpty() }
        if (enforceMonotonic && trustDomain != null) {
          throw GodotNuxBridgeFailure(
            "unsupportedOperation",
            "Android NuxTrustPolicy.Signed does not yet support antiRollbackTrustDomain across key rotation; omit antiRollbackTrustDomain or wait for native Android SDK support.",
          )
        }
        val watermarkFile = obj.optString("watermarkStoragePath", "").takeIf { it.isNotEmpty() }?.let(::File)
        NuxTrustPolicy.Signed(
          publicKeys = keys,
          bundleId = bundleId,
          minimumVersion = minimumVersion,
          enforceExpiration = obj.optBoolean("enforceExpiration", true),
          clockSkewToleranceMillis = obj.optLong("clockSkewToleranceMs") ?: NuxTrustPolicy.Signed.DEFAULT_CLOCK_SKEW_MILLIS,
          enforceMonotonicVersion = enforceMonotonic,
          watermarkStoreFile = watermarkFile,
        )
      }
      else -> throw GodotNuxBridgeFailure("invalidTrustPolicy", "Unknown NuxTrustPolicy kind '$kind'.")
    }

    internal fun parseCachePolicy(value: String): NuxCachePolicy = when (value) {
      "cache_first_then_refresh" -> NuxCachePolicy.CACHE_FIRST_THEN_REFRESH
      "network_first_with_fallback" -> NuxCachePolicy.NETWORK_FIRST_WITH_FALLBACK
      "cache_only" -> NuxCachePolicy.CACHE_ONLY
      else -> throw GodotNuxBridgeFailure("invalidArgument", "Unknown NuxCachePolicy '$value'.")
    }

    internal fun parsePresentationMode(value: String): NuxPresentationMode = when (value) {
      "automatic" -> NuxPresentationMode.AUTOMATIC
      "inline_only" -> throw GodotNuxBridgeFailure(
        "unsupportedOperation",
        "Godot standalone Nux only supports modal presentation ('automatic' or 'native_modals').",
      )
      "native_modals" -> NuxPresentationMode.NATIVE_MODALS
      else -> throw GodotNuxBridgeFailure("invalidArgument", "Unknown NuxPresentationMode '$value'.")
    }

    internal fun parseColorScheme(value: String): NuxColorSchemeMode = when (value) {
      "system" -> NuxColorSchemeMode.SYSTEM
      "light" -> NuxColorSchemeMode.LIGHT
      "dark" -> NuxColorSchemeMode.DARK
      else -> throw GodotNuxBridgeFailure("invalidArgument", "Unknown NuxColorSchemeMode '$value'.")
    }

    internal fun parseWireExternKeys(array: JsonArray?): List<NuxExternKey> {
      if (array == null) return emptyList()
      val result = ArrayList<NuxExternKey>(array.size)
      for (element in array) {
        val entry = element as? JsonObject
          ?: throw GodotNuxBridgeFailure("invalidArgument", "Extern key entry must be an object.")
        val name = entry.optString("name", "")
        if (name.isEmpty()) throw GodotNuxBridgeFailure("invalidArgument", "Extern key requires a non-empty name.")
        result.add(NuxExternKey(library = entry.optString("library", "").takeIf { it.isNotEmpty() }, name = name))
      }
      return result
    }

    internal fun parseValueMap(obj: JsonObject): Map<String, NuxValue> {
      val result = LinkedHashMap<String, NuxValue>(obj.size)
      for ((k, v) in obj) {
        val item = v as? JsonObject
          ?: throw GodotNuxBridgeFailure("invalidValue", "Expected tagged NuxValue object for '$k'.")
        result[k] = parseValue(item, 0)
      }
      return result
    }

    internal fun parseValue(obj: JsonObject, depth: Int): NuxValue {
      if (depth > 64) throw GodotNuxBridgeFailure("invalidValue", "NuxValue exceeds maximum nesting depth.")
      return when (val tag = obj.optString("t", "")) {
        "null" -> NuxValue.Null
        "bool" -> NuxValue.Bool(obj.requireBoolean("v"))
        "number" -> {
          val v = obj.requireDouble("v")
          if (!v.isFinite()) throw GodotNuxBridgeFailure("invalidValue", "Non-finite number in NuxValue.")
          NuxValue.Number(v)
        }
        "string" -> NuxValue.StringValue(obj.requireString("v"))
        "duration_ms" -> NuxValue.DurationMillis(parseStrictLong(obj["v"], "duration_ms"))
        "moment_ms" -> NuxValue.MomentMillis(parseStrictLong(obj["v"], "moment_ms"))
        "list" -> {
          val arr = obj.optArray("v")
            ?: throw GodotNuxBridgeFailure("invalidValue", "Expected list array in NuxValue.")
          val items = ArrayList<NuxValue>(arr.size)
          for (element in arr) {
            val child = element as? JsonObject
              ?: throw GodotNuxBridgeFailure("invalidValue", "Expected tagged NuxValue in list.")
            items.add(parseValue(child, depth + 1))
          }
          NuxValue.ListValue(items)
        }
        "record" -> {
          val fieldsObj = obj.optObject("v")
            ?: throw GodotNuxBridgeFailure("invalidValue", "Expected record object in NuxValue.")
          val fields = LinkedHashMap<String, NuxValue>(fieldsObj.size)
          for ((k, v) in fieldsObj) {
            val child = v as? JsonObject
              ?: throw GodotNuxBridgeFailure("invalidValue", "Expected tagged NuxValue for record field '$k'.")
            fields[k] = parseValue(child, depth + 1)
          }
          NuxValue.Record(fields)
        }
        else -> throw GodotNuxBridgeFailure("invalidValue", "Unknown tagged NuxValue tag '$tag'.")
      }
    }

    internal fun encodeValue(value: NuxValue): JsonObject = when (value) {
      NuxValue.Null -> buildJsonObject { put("t", "null") }
      is NuxValue.Bool -> buildJsonObject { put("t", "bool"); put("v", value.value) }
      is NuxValue.Number -> buildJsonObject { put("t", "number"); put("v", if (value.value.isFinite()) value.value else 0.0) }
      is NuxValue.StringValue -> buildJsonObject { put("t", "string"); put("v", value.value) }
      is NuxValue.DurationMillis -> buildJsonObject { put("t", "duration_ms"); put("v", value.milliseconds.toString()) }
      is NuxValue.MomentMillis -> buildJsonObject { put("t", "moment_ms"); put("v", value.milliseconds.toString()) }
      is NuxValue.ListValue -> buildJsonObject {
        put("t", "list")
        put("v", buildJsonArray { for (item in value.items) add(encodeValue(item)) })
      }
      is NuxValue.Record -> buildJsonObject {
        put("t", "record")
        put("v", buildJsonObject { for ((k, v) in value.fields) put(k, encodeValue(v)) })
      }
    }

    internal fun encodeValueMap(values: Map<String, NuxValue>): JsonObject = buildJsonObject {
      for ((k, v) in values) put(k, encodeValue(v))
    }

    private fun parseStrictLong(raw: JsonElement?, field: String): Long {
      val prim = raw as? JsonPrimitive
      if (prim == null || prim is JsonNull) {
        throw GodotNuxBridgeFailure("invalidValue", "Expected integer milliseconds for $field.")
      }
      if (prim.isString) {
        return prim.content.toLongOrNull()
          ?: throw GodotNuxBridgeFailure("invalidValue", "Expected 64-bit integer string for $field.")
      }
      prim.longOrNull?.let { return it }
      val d = prim.doubleOrNull
      if (d == null || !d.isFinite() || d % 1.0 != 0.0) {
        throw GodotNuxBridgeFailure("invalidValue", "Expected integer milliseconds for $field.")
      }
      return d.toLong()
    }

    internal fun parseExternResult(resultJson: String): NuxExternResult {
      val obj = runCatching { Json.parseToJsonElement(resultJson) as? JsonObject }.getOrNull()
        ?: return NuxExternResult.Failure(NuxFailureCode.SHAPE, "invalid_extern_result", "Malformed extern result JSON.")
      return when (obj.optString("kind", "")) {
        "ok" -> {
          val valueObj = obj.optObject("value")
          if (valueObj == null) NuxExternResult.Ok(null)
          else runCatching { NuxExternResult.Ok(parseValue(valueObj, 0)) }
            .getOrElse { NuxExternResult.Failure(NuxFailureCode.SHAPE, "invalid_extern_value", it.message ?: "Malformed value.") }
        }
        "fields" -> {
          val arr = obj.optArray("fields")
            ?: return NuxExternResult.Failure(NuxFailureCode.SHAPE, "invalid_extern_fields", "Missing extern fields.")
          runCatching {
            val values = ArrayList<NuxValue>(arr.size)
            for (element in arr) {
              val item = element as? JsonObject
                ?: throw GodotNuxBridgeFailure("invalidValue", "Expected tagged NuxValue in fields.")
              values.add(parseValue(item, 0))
            }
            NuxExternResult.Fields(values)
          }.getOrElse { NuxExternResult.Failure(NuxFailureCode.SHAPE, "invalid_extern_fields", it.message ?: "Malformed fields.") }
        }
        else -> {
          val code = NuxFailureCode.entries.firstOrNull { it.wireValue == obj.optString("code", "") } ?: NuxFailureCode.ERROR
          NuxExternResult.Failure(code, obj.optString("reason", "extern_failed"), obj.optString("message", "Godot extern handler failed."))
        }
      }
    }

    internal fun parseStoreProductResponse(json: String): Result<NuxStoreProduct?> {
      val obj = runCatching { Json.parseToJsonElement(json) as? JsonObject }.getOrNull()
        ?: return Result.failure(NuxStoreError.Other("Malformed store product response."))
      val errorCode = obj.optString("errorCode", "").takeIf { it.isNotEmpty() }
      if (errorCode != null) return Result.failure(parseStoreError(errorCode, obj.optString("errorMessage", "").takeIf { it.isNotEmpty() }))
      if (!obj.optBoolean("found", false)) return Result.success(null)
      val raw = obj.optObject("product") ?: return Result.success(null)
      val id = raw.optString("id", "").takeIf { it.isNotEmpty() } ?: return Result.success(null)
      val offer = raw.optObject("offer")?.let { rawOffer ->
        val kind = NuxStoreOfferKind.entries.firstOrNull { it.wireValue == rawOffer.optString("kind", "") } ?: return@let null
        NuxStoreOffer(
          kind = kind,
          price = rawOffer.optString("price", "").takeIf { it.isNotEmpty() },
          period = rawOffer.optString("period", "").takeIf { it.isNotEmpty() },
          units = rawOffer.optDouble("units"),
          periods = rawOffer.optDouble("periods"),
          eligible = rawOffer.optBoolean("eligible", true),
        )
      }
      return Result.success(
        NuxStoreProduct(
          id = id,
          title = raw.optString("title", ""),
          price = raw.optString("price", ""),
          period = raw.optString("period", ""),
          perMonth = raw.optString("perMonth", "").takeIf { it.isNotEmpty() },
          owned = raw.optBoolean("owned", false),
          offer = offer,
        ),
      )
    }

    internal fun parseStoreHasResponse(json: String): Result<Boolean> {
      val obj = runCatching { Json.parseToJsonElement(json) as? JsonObject }.getOrNull()
        ?: return Result.failure(NuxStoreError.Other("Malformed store entitlement response."))
      val errorCode = obj.optString("errorCode", "").takeIf { it.isNotEmpty() }
      if (errorCode != null) return Result.failure(parseStoreError(errorCode, obj.optString("errorMessage", "").takeIf { it.isNotEmpty() }))
      return Result.success(obj.optBoolean("owned", false))
    }

    private fun parseStoreError(code: String, message: String?): NuxStoreError = when (code) {
      "offline" -> NuxStoreError.Offline(message ?: "You're offline.")
      "timeout" -> NuxStoreError.Timeout(message ?: "The store did not answer in time.")
      else -> NuxStoreError.Other(message ?: "Store lookup failed.")
    }

    private fun parseStorePurchaseStatus(raw: String): NuxStorePurchaseStatus =
      NuxStorePurchaseStatus.entries.firstOrNull { it.wireValue == raw } ?: NuxStorePurchaseStatus.FAILED

    internal fun encodeOutcomePayload(sessionId: String, outcome: NuxOutcome): JsonObject = when (outcome) {
      NuxOutcome.Exited -> buildJsonObject {
        put("sessionId", sessionId)
        put("kind", "exited")
      }
      is NuxOutcome.Dismissed -> buildJsonObject {
        put("sessionId", sessionId)
        put("kind", "dismissed")
        if (outcome.reason != null) put("reason", outcome.reason)
      }
      is NuxOutcome.Failed -> {
        val (code, message) = errorCodeAndMessage(outcome.error)
        buildJsonObject {
          put("sessionId", sessionId)
          put("kind", "failed")
          put("errorCode", code)
          put("errorMessage", message)
        }
      }
    }

    fun errorCodeAndMessage(error: Throwable): Pair<String, String> {
      if (error is GodotNuxBridgeFailure) return error.code to (error.message ?: error.code)
      if (error is NuxError) {
        val code = when (error) {
          is NuxError.BundleNotFound -> "bundleNotFound"
          is NuxError.BoundaryEscape -> "outsideAppBundle"
          is NuxError.InvalidManifest -> "invalidManifest"
          is NuxError.InvalidTrustPolicy -> "invalidTrustPolicy"
          is NuxError.UnsupportedPlanFormat -> "unsupportedPlanFormat"
          is NuxError.UnsupportedEngineApi -> "unsupportedEngineApi"
          is NuxError.SignatureRequired -> "missingSignature"
          is NuxError.SignatureInvalid -> "invalidSignature"
          is NuxError.PublicKeyInvalid -> "invalidPublicKey"
          is NuxError.BundleIdMismatch -> "bundleIdMismatch"
          is NuxError.VersionRollback -> "rollbackRejected"
          is NuxError.ManifestExpired -> "expired"
          is NuxError.IntegrityMismatch -> "integrityMismatch"
          is NuxError.AssetNotFound -> "assetNotFound"
          is NuxError.UnsupportedMediaType -> "unsupportedMediaType"
          is NuxError.LimitExceeded -> "limitExceeded"
          is NuxError.InvalidArchive -> "invalidArchive"
          is NuxError.UntrustedFeature -> "untrustedFeature"
          is NuxError.NetworkError -> "networkError"
          is NuxError.Offline -> "offline"
          is NuxError.InvalidValue -> "invalidValue"
          is NuxError.StartFailed -> "startFailed"
          is NuxError.MachineFault -> error.code
          is NuxError.UnsupportedPlatform -> "unsupportedPlatform"
          is NuxError.IoError -> "ioError"
        }
        return code to (error.message ?: code)
      }
      return "nuxError" to (error.message ?: error.toString())
    }

    private fun JsonObject.optObject(key: String): JsonObject? = this[key] as? JsonObject
    private fun JsonObject.optArray(key: String): JsonArray? = this[key] as? JsonArray
    private fun JsonObject.optPrimitive(key: String): JsonPrimitive? = (this[key] as? JsonPrimitive)?.takeUnless { it is JsonNull }
    private fun JsonObject.optString(key: String, default: String): String =
      optPrimitive(key)?.takeIf { it.isString }?.content ?: default
    private fun JsonObject.optBoolean(key: String, default: Boolean): Boolean =
      optPrimitive(key)?.takeUnless { it.isString }?.booleanOrNull ?: default
    private fun JsonObject.optInt(key: String): Int? =
      optPrimitive(key)?.takeUnless { it.isString }?.intOrNull
    private fun JsonObject.optLong(key: String): Long? =
      optPrimitive(key)?.takeUnless { it.isString }?.longOrNull
    private fun JsonObject.optDouble(key: String): Double? =
      optPrimitive(key)?.takeUnless { it.isString }?.doubleOrNull
    private fun JsonObject.requireString(key: String): String =
      optPrimitive(key)?.takeIf { it.isString }?.content
        ?: throw GodotNuxBridgeFailure("invalidValue", "Expected string for '$key'.")
    private fun JsonObject.requireBoolean(key: String): Boolean =
      optPrimitive(key)?.takeUnless { it.isString }?.booleanOrNull
        ?: throw GodotNuxBridgeFailure("invalidValue", "Expected boolean for '$key'.")
    private fun JsonObject.requireDouble(key: String): Double =
      optPrimitive(key)?.takeUnless { it.isString }?.doubleOrNull
        ?: throw GodotNuxBridgeFailure("invalidValue", "Expected number for '$key'.")
  }
}

internal class GodotNuxBridgeFailure(val code: String, message: String) : IllegalStateException(message)
