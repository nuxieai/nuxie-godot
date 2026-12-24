package ai.nuxie.godot

import ai.nuxie.sdk.*
import ai.nuxie.sdk.billing.PurchaseHandlingMode
import ai.nuxie.sdk.features.FeatureAccess
import ai.nuxie.sdk.features.FeatureInfo
import ai.nuxie.sdk.features.SpendResult
import ai.nuxie.sdk.webfunnel.WebClaimRedemptionResult
import ai.nuxie.sdk.webfunnel.WebFunnelException
import ai.nuxie.sdk.webfunnel.WebSession
import ai.nuxie.sdk.webfunnel.WebSessionRequest
import ai.nuxie.sdk.webfunnel.WebSessionStatus
import kotlinx.coroutines.*
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.lang.ref.WeakReference

class NuxieGodotBridge(activity: android.app.Activity, private val callback: Callback) {
  interface Callback { fun onMessage(message: String) }
  @Volatile private var activityReference = WeakReference(activity)
  private val context = activity.applicationContext
  private val application: android.app.Application? = activity.application
  private val lifecycleCallbacks = object : android.app.Application.ActivityLifecycleCallbacks {
    override fun onActivityCreated(activity: android.app.Activity, savedInstanceState: android.os.Bundle?) {
      activityReference = WeakReference(activity)
    }
    override fun onActivityStarted(activity: android.app.Activity) {
      activityReference = WeakReference(activity)
    }
    override fun onActivityResumed(activity: android.app.Activity) {
      activityReference = WeakReference(activity)
    }
    override fun onActivityPaused(activity: android.app.Activity) {}
    override fun onActivityStopped(activity: android.app.Activity) {}
    override fun onActivitySaveInstanceState(activity: android.app.Activity, outState: android.os.Bundle) {}
    override fun onActivityDestroyed(activity: android.app.Activity) {
      if (activityReference.get() === activity) activityReference = WeakReference(null)
    }
  }
  init {
    application?.registerActivityLifecycleCallbacks(lifecycleCallbacks)
  }
  fun updateActivity(activity: android.app.Activity) {
    activityReference = WeakReference(activity)
  }
  companion object {
    const val NAME = "Nuxie"
    private var owner = WeakReference<NuxieGodotBridge>(null)
    private var configurationKey: String? = null
    private val lifecycleScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var shutdownOperation: Deferred<Unit>? = null
  }
  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private var session: String? = null
  private var snapshotJob: Job? = null
  private var handledIntentKey: String? = null
  private val cachedWebSessions = LinkedHashMap<String, WebSession>()
  private val purchases = NuxiePurchaseDelegateBridge(emitEvent = { name, value -> scope.launch { send(name, value) } })
  private val standalone = GodotNuxStandaloneBridge(
    applicationContext = context,
    scope = scope,
    activityProvider = { activityReference.get() },
    emitMessage = { message -> callback.onMessage(message) },
  )
  private val listener = object : NuxieListener {
    override fun onAppActionRequested(sdk: Nuxie, action: AppAction) {
      scope.launch { send("appAction", action.toWire()) }
    }
    override fun onWebClaimRedeemed(sdk: Nuxie, result: WebClaimRedemptionResult) {
      scope.launch {
        send("webClaimRedeemed", result.toWire() + ("identityGeneration" to Nuxie.features.snapshot.value.identityGeneration.toString()))
      }
    }
  }
  fun invalidate() {
    application?.unregisterActivityLifecycleCallbacks(lifecycleCallbacks)
    scope.launch {
      snapshotJob?.cancel(); purchases.cancelPending("runtime_invalidated"); cachedWebSessions.clear(); handledIntentKey = null; standalone.cancelAll("runtime_invalidated")
      session = null
      if (owner.get() === this@NuxieGodotBridge) { owner.clear(); if (Nuxie.listener === listener) Nuxie.listener = null }
      scope.cancel()
    }
  }
  private class Promise(private val id: String, private val callback: Callback) {
    fun resolve(value: Any?) { callback.onMessage(JSONObject(mapOf("requestId" to id, "result" to (value ?: JSONObject.NULL))).toString()) }
    fun reject(code: String, message: String?, error: Exception) {
      val payload = mutableMapOf<String, Any?>("code" to code, "message" to (message ?: "Native operation failed"))
      if (error is WebFunnelException) {
        payload["isWebFunnelError"] = true
        payload["isRetryable"] = error.isRetryable
        error.statusCode?.let { payload["statusCode"] = it }
        error.manageUrl?.let { payload["manageUrl"] = it }
        error.retryAfterMillis?.let { payload["retryAfterMs"] = it }
      }
      callback.onMessage(JSONObject(mapOf("requestId" to id, "error" to payload)).toString())
    }
  }
  fun dispatch(json: String) {
    val request = JSONObject(json)
    val promise = Promise(request.getString("requestId"), callback)
    try {
      val a = request.getJSONObject("arguments")
      val s = a.optString("session")
      when(request.getString("method")) {
        "nuxPreload" -> runStandalone(promise) { standalone.preload(a.getString("sourceJson")); null }
        "nuxPresent" -> runStandalone(promise) { standalone.present(a.getString("startPayloadJson")); null }
        "nuxUpdateResources" -> runStandalone(promise) { standalone.updateResources(a.getString("sessionId"), a.getString("resourcesJson")); null }
        "nuxSetColorScheme" -> runStandalone(promise) { standalone.setColorScheme(a.getString("sessionId"), a.getString("colorScheme")); null }
        "nuxUpdateHandlers" -> runStandalone(promise) { standalone.updateHandlers(a.getString("sessionId"), a.getString("handlersJson")); null }
        "nuxDismiss" -> runStandalone(promise) { standalone.dismiss(a.getString("sessionId"), a.optString("reason", "").takeIf { it.isNotEmpty() }); null }
        "nuxDetach" -> runStandalone(promise) { standalone.cancelAll("runtime_detached"); null }
        "completeNuxExternCall" -> runStandalone(promise) { standalone.completeExternCall(a.getString("requestId"), a.getString("resultJson")); null }
        "completeNuxStoreProduct" -> runStandalone(promise) { standalone.completeStoreProduct(a.getString("requestId"), a.getString("responseJson")); null }
        "completeNuxStoreHas" -> runStandalone(promise) { standalone.completeStoreHas(a.getString("requestId"), a.getString("responseJson")); null }
        "completeNuxStoreStatus" -> runStandalone(promise) { standalone.completeStoreStatus(a.getString("requestId"), a.getString("status")); null }
        "configure" -> configure(a.getString("configuration"), promise)
        "shutdown" -> shutdown(s, promise)
        "identify" -> identify(s, a.getString("customerId"), a.getString("properties"), promise)
        "reset" -> reset(s, promise)
        "getIdentity" -> getIdentity(s, promise)
        "trigger" -> trigger(s, a.getString("event"), a.getString("properties"), promise)
        "dismiss" -> dismiss(s, promise)
        "navigate" -> navigate(s, a.getString("url"), promise)
        "canHandleWebClaimUrl" -> canHandleWebClaimUrl(a.getString("url"), a.getString("options"), promise)
        "handleDeepLink" -> handleDeepLink(s, a.getString("url"), a.getString("options"), promise)
        "handleIntent" -> handleIntent(s, a.getString("options"), promise)
        "redeemWebClaimUrl" -> redeemWebClaimUrl(s, a.getString("url"), a.getString("options"), promise)
        "redeemWebClaimToken" -> redeemWebClaimToken(s, a.getString("token"), promise)
        "prepareWebSession" -> prepareWebSession(s, a.getString("request"), promise)
        "openWebSession" -> openWebSession(s, a.strictNullableString("webSession"), a.strictNullableString("request"), promise)
        "getWebSessionStatus" -> getWebSessionStatus(s, a.getString("sessionId"), promise)
        "reconcilePendingWebSession" -> reconcilePendingWebSession(s, promise)
        "hasFeature" -> hasFeature(s, a.getString("featureId"), a.getString("options"), promise)
        "spendFeature" -> spendFeature(s, a.getString("featureId"), a.getString("options"), promise)
        "refreshFeatures" -> refreshFeatures(s, promise)
        "completePurchase" -> completePurchase(s, a.getString("requestId"), a.getString("result"), promise)
        "completeRestore" -> completeRestore(s, a.getString("requestId"), a.getString("result"), promise)
        else -> throw BridgeFailure("invalidMethod", "Unknown bridge method")
      }
    } catch (e: Exception) { promise.reject("invalidArgument", e.message, e) }
  }
  private fun send(name: String, payload: Map<String, Any?>) {
    val attached = session ?: return
    callback.onMessage(mapOf("session" to attached, "name" to name, "payload" to payload).toWireJsonString())
  }
  private fun runStandalone(promise: Promise, block: suspend () -> Any?) {
    scope.launch {
      try {
        promise.resolve(block())
      } catch (error: Exception) {
        val (code, message) = GodotNuxStandaloneBridge.errorCodeAndMessage(error)
        promise.reject(code, message, error)
      }
    }
  }
  private fun run(promise: Promise, attached: String? = null, block: suspend () -> Any?) {
    scope.launch {
      try {
        if (attached != null && (attached != session || owner.get() !== this@NuxieGodotBridge)) throw BridgeFailure("sessionExpired", "Configure Nuxie in this runtime first")
        promise.resolve(block())
      } catch (error: WebFunnelException) {
        promise.reject(error.code, error.message, error)
      } catch (error: Exception) { promise.reject((error as? BridgeFailure)?.code ?: "nativeError", error.message, error) }
    }
  }
  private fun configure(configuration: String, promise: Promise) = run(promise) {
    if (shutdownOperation != null) throw BridgeFailure("lifecycleBusy", "Await native shutdown before configuring")
    if (!android.os.Process.is64Bit()) throw BridgeFailure("unsupportedArchitecture", "Nuxie requires a 64-bit Android process")
    val input = JSONObject(configuration)
    if (input.getInt("contract") != 1) throw BridgeFailure("incompatibleBridge", "Rebuild the app with the matching native SDK")
    val attached = input.getString("session")
    val apiKey = input.getString("apiKey")
    require(apiKey.isNotBlank() && attached.isNotBlank())
    input.remove("session")
    val key = JSONObject(input.toMap().toSortedMap()).toString()
    if (owner.get() != null && owner.get() !== this) throw BridgeFailure("engineAlreadyAttached", "Another runtime owns Nuxie")
    if (!Nuxie.isSetup) configurationKey = null
    if (configurationKey != null && configurationKey != key) throw BridgeFailure("alreadyConfigured", "Shutdown before changing configuration")
    if (Nuxie.isSetup && configurationKey == null) throw BridgeFailure("alreadyConfigured", "Nuxie was configured outside Godot")
    owner = WeakReference(this); session = attached
    purchases.cancelPending("session_replaced"); snapshotJob?.cancel(); cachedWebSessions.clear(); handledIntentKey = null
    try {
      val activity = activityReference.get()?.takeUnless { it.isFinishing || it.isDestroyed }
        ?: throw BridgeFailure("missingActivity", "The Godot Activity is no longer available")
      val config = NuxieConfiguration(apiKey = apiKey).apply {
        environment = if (input.optString("environment") == "development") NuxieEnvironment.DEVELOPMENT else NuxieEnvironment.PRODUCTION
        logLevel = when(input.optString("logLevel")) {
          "verbose" -> LogLevel.VERBOSE; "debug" -> LogLevel.DEBUG; "info" -> LogLevel.INFO
          "error" -> LogLevel.ERROR; "none" -> LogLevel.NONE; else -> LogLevel.WARN
        }
        experiencesEnabled = input.optBoolean("experiencesEnabled", true)
        purchaseHandlingMode = if (input.optString("purchaseHandlingMode") == "observer") PurchaseHandlingMode.APP_MANAGED else PurchaseHandlingMode.NUXIE_MANAGED
        purchaseDelegate = if (input.optBoolean("externalBilling")) purchases else null
      }
      if ((context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
        activity.intent?.getStringExtra("NUXIE_GODOT_API_ENDPOINT")?.let {
          config.testingOverrides.apiEndpoint = java.net.URL(it)
        }
      }
      Nuxie.listener = listener
      if (Nuxie.isSetup) Nuxie.setPurchaseDelegate(config.purchaseDelegate)
      else Nuxie.setup(activity, config)
      configurationKey = key
      snapshotJob = scope.launch { Nuxie.features.snapshot.collect { send("features", it.toWire()) } }
      JSONObject(mapOf("session" to attached, "contract" to 1, "nativeVersion" to Nuxie.version,
        "snapshot" to Nuxie.features.snapshot.value.toWire())).toString()
    } catch (error: Exception) {
      if (!Nuxie.isSetup) { owner.clear(); session = null; if (Nuxie.listener === listener) Nuxie.listener = null }
      throw error
    }
  }
  private fun shutdown(session: String, promise: Promise) = run(promise) {
    require(session.isNotBlank())
    shutdownOperation?.let { it.await(); return@run null }
    if (owner.get() == null && configurationKey == null && !Nuxie.isSetup) {
      this.session = null
      return@run null
    }
    // A replacement engine can tear down Godot's retained, unowned setup.
    if (owner.get() == null && configurationKey != null) {
      owner = WeakReference(this)
      this.session = session
    }
    if (owner.get() !== this || this.session != session) throw BridgeFailure("sessionExpired", "This runtime does not own the native setup")
    snapshotJob?.cancel(); purchases.cancelPending("shutdown"); cachedWebSessions.clear(); handledIntentKey = null
    // Native teardown outlives cancellation of the destroyed runtime's scope.
    val operation = lifecycleScope.async(start = CoroutineStart.LAZY) {
      try {
        withContext(Dispatchers.Default) { Nuxie.shutdownAndAwait() }
        if (Nuxie.listener === listener) Nuxie.listener = null
        this@NuxieGodotBridge.session = null; owner.clear(); configurationKey = null
      } finally {
        shutdownOperation = null
      }
    }
    shutdownOperation = operation
    operation.await()
    null
  }
  private fun identify(session: String, customerId: String, properties: String, promise: Promise) = run(promise, session) {
    val normalizedId = customerId.trim()
    if (!Nuxie.isIdentified || Nuxie.distinctId != normalizedId) {
      cachedWebSessions.clear()
    }
    val options = JSONObject(properties)
    Nuxie.identify(customerId, options.optJSONObject("properties")?.toMap(), options.optJSONObject("propertiesSetOnce")?.toMap()); JSONObject(Nuxie.features.snapshot.value.toWire()).toString()
  }
  private fun reset(session: String, promise: Promise) = run(promise, session) { cachedWebSessions.clear(); Nuxie.reset(); JSONObject(Nuxie.features.snapshot.value.toWire()).toString() }
  private fun getIdentity(session: String, promise: Promise) = run(promise, session) {
    JSONObject(mapOf("distinctId" to Nuxie.distinctId, "anonymousId" to Nuxie.anonymousId, "isIdentified" to Nuxie.isIdentified)).toString()
  }
  private fun trigger(session: String, event: String, properties: String, promise: Promise) = run(promise, session) { Nuxie.trigger(event, JSONObject(properties).toMap()); null }
  private fun dismiss(session: String, promise: Promise) = run(promise, session) { Nuxie.dismiss(); null }
  private fun navigate(session: String, url: String, promise: Promise) = run(promise, session) {
    if (url.isBlank()) throw BridgeFailure("invalidArgument", "Missing or empty url")
    JSONObject(mapOf("handled" to Nuxie.navigate(url))).toString()
  }
  private fun canHandleWebClaimUrl(url: String, options: String, promise: Promise) = run(promise) {
    val param = parseJsonObjectArg(options, "options").strictNullableString("claimQueryParameter")?.trim()?.takeIf { it.isNotEmpty() }
    mapOf("canHandle" to Nuxie.canHandleWebClaimUrl(url, param)).toWireJsonString()
  }
  private fun handleDeepLink(session: String, url: String, options: String, promise: Promise) = run(promise, session) {
    val param = parseJsonObjectArg(options, "options").strictNullableString("claimQueryParameter")?.trim()?.takeIf { it.isNotEmpty() }
    val result = Nuxie.handleDeepLink(url, param).webClaimOrNull()
    mapOf("result" to result?.toWire()).toWireJsonString()
  }
  private fun handleIntent(session: String, options: String, promise: Promise) = run(promise, session) {
    val activity = requireLiveActivity()
    val intent = activity.intent
    val intentKey = intent?.let { "${System.identityHashCode(it)}:${it.dataString ?: ""}" }
    if (intentKey != null && intentKey == handledIntentKey) {
      return@run mapOf("result" to null).toWireJsonString()
    }
    val param = parseJsonObjectArg(options, "options").strictNullableString("claimQueryParameter")?.trim()?.takeIf { it.isNotEmpty() }
    val deepLinkResult = Nuxie.handleIntent(intent, param)
    if (deepLinkResult != null && intentKey != null) {
      handledIntentKey = intentKey
    }
    mapOf("result" to deepLinkResult.webClaimOrNull()?.toWire()).toWireJsonString()
  }
  private fun redeemWebClaimUrl(session: String, url: String, options: String, promise: Promise) = run(promise, session) {
    val trimmed = url.trim()
    if (trimmed.isEmpty()) throw BridgeFailure("invalidArgument", "Missing or empty url")
    val param = parseJsonObjectArg(options, "options").strictNullableString("claimQueryParameter")?.trim()?.takeIf { it.isNotEmpty() }
    val result = Nuxie.redeemWebClaim(android.net.Uri.parse(trimmed), param)
      ?: throw WebFunnelException(
        code = "invalid_url",
        message = "URL does not carry a valid web claim token.",
        isRetryable = false,
      )
    result.toWire().toWireJsonString()
  }
  private fun redeemWebClaimToken(session: String, token: String, promise: Promise) = run(promise, session) {
    val trimmed = token.trim()
    if (trimmed.isEmpty()) throw BridgeFailure("invalidArgument", "Missing or empty token")
    Nuxie.redeemWebClaim(trimmed).toWire().toWireJsonString()
  }
  private fun prepareWebSession(session: String, request: String, promise: Promise) = run(promise, session) {
    val prepared = Nuxie.prepareWebSession(parseWebSessionRequestJson(request))
    cacheWebSession(prepared)
    prepared.toWire().toWireJsonString()
  }
  private fun openWebSession(
    session: String,
    webSession: String?,
    request: String?,
    promise: Promise,
  ) = run(promise, session) {
    val hasSession = webSession != null
    val hasRequest = request != null
    if (hasSession == hasRequest) {
      throw BridgeFailure("invalidArgument", "openWebSession requires either webSession or request")
    }
    val activity = requireLiveActivity()
    if (webSession != null) {
      val resolved = resolveWebSessionJson(webSession)
      Nuxie.openWebSession(activity, resolved)
      resolved.toWire().toWireJsonString()
    } else {
      val opened = Nuxie.openWebSession(activity, parseWebSessionRequestJson(request!!))
      cacheWebSession(opened)
      opened.toWire().toWireJsonString()
    }
  }
  private fun getWebSessionStatus(session: String, sessionId: String, promise: Promise) = run(promise, session) {
    val trimmed = sessionId.trim()
    if (trimmed.isEmpty()) throw BridgeFailure("invalidArgument", "Missing or empty sessionId")
    Nuxie.getWebSessionStatus(trimmed).toWire().toWireJsonString()
  }
  private fun reconcilePendingWebSession(session: String, promise: Promise) = run(promise, session) {
    Nuxie.reconcilePendingWebSession()
    null
  }
  private fun requireLiveActivity(): android.app.Activity {
    val activity = activityReference.get()
    if (activity == null || activity.isFinishing || activity.isDestroyed) {
      throw BridgeFailure("missingActivity", "A foreground Activity is required for this Web Funnel operation")
    }
    return activity
  }
  private fun cacheWebSession(session: WebSession) {
    cachedWebSessions.remove(session.sessionId)
    cachedWebSessions[session.sessionId] = session
    while (cachedWebSessions.size > 64) {
      val oldest = cachedWebSessions.keys.firstOrNull() ?: break
      cachedWebSessions.remove(oldest)
    }
  }
  private fun resolveWebSessionJson(rawJson: String): WebSession {
    val input = parseJsonObjectArg(rawJson, "session")
    val sessionId = input.strictNullableString("sessionId")?.trim()?.takeIf { it.isNotEmpty() }
      ?: throw BridgeFailure("invalidArgument", "Missing sessionId")
    val sessionUrl = input.strictNullableString("sessionUrl")?.trim()?.takeIf { it.isNotEmpty() }
      ?: throw BridgeFailure("invalidArgument", "Missing sessionUrl")
    val expiresAtMs = input.strictNonNegativeLong("expiresAtMs")
    val precreatedStripeSessionId = input.strictNullableString("precreatedStripeSessionId")?.trim()?.takeIf { it.isNotEmpty() }
    val cached = cachedWebSessions[sessionId]
    if (cached != null &&
      cached.sessionUrl == sessionUrl &&
      cached.expiresAtMillis == expiresAtMs &&
      cached.precreatedStripeSessionId == precreatedStripeSessionId
    ) {
      return cached
    }
    throw WebFunnelException(
      code = "web_session_identity_mismatch",
      message = "Web session is no longer active or belongs to a different account; prepare a fresh session.",
      isRetryable = false,
    )
  }
  private fun hasFeature(session: String, featureId: String, options: String, promise: Promise) = run(promise, session) {
    val input = JSONObject(options)
    val result = Nuxie.hasFeature(featureId, input.positiveInt("requiredBalance", 1), input.optBoolean("refresh", false))
    JSONObject(result.toWire()).toString()
  }
  private fun spendFeature(session: String, featureId: String, options: String, promise: Promise) = run(promise, session) {
    val input = JSONObject(options)
    val operation = input.getString("operation")
    if (operation.isBlank()) throw BridgeFailure("invalidArgument", "Missing or empty operation")
    val result = Nuxie.spendFeature(featureId, input.positiveInt("amount", 1), operation)
    JSONObject(result.toWire()).toString()
  }
  private fun refreshFeatures(session: String, promise: Promise) = run(promise, session) {
    val features = Nuxie.refreshFeatures()
    JSONObject(mapOf("all" to features.mapValues { it.value.toWire() })).toString()
  }
  private fun completePurchase(session: String, requestId: String, result: String, promise: Promise) = run(promise, session) { purchases.completePurchase(requestId, JSONObject(result).toMap()); null }
  private fun completeRestore(session: String, requestId: String, result: String, promise: Promise) = run(promise, session) { purchases.completeRestore(requestId, JSONObject(result).toMap()); null }
}
internal class BridgeFailure(val code: String, message: String) : IllegalStateException(message)
internal fun AppAction.toWire(): Map<String, Any?> = mapOf(
  "name" to name,
  "payload" to payload?.mapValues { (_, v) -> when(v) {
    is AppActionValue.String -> v.value; is AppActionValue.Int -> v.value
    is AppActionValue.Double -> v.value; is AppActionValue.Bool -> v.value
  } },
  "experience" to mapOf(
    "experienceId" to experience.experienceId,
    "experienceVersion" to experience.experienceVersion,
  ),
)
internal fun FeatureAccess.toWire(): Map<String, Any?> = mapOf(
  "featureId" to featureId,
  "allowed" to allowed,
  "isMetered" to isMetered,
  "unlimited" to unlimited,
  "balance" to balance,
  "endsAtMs" to endsAtMillis,
  "staleAtMs" to staleAtMillis,
)
internal fun SpendResult.toWire(): Map<String, Any?> = mapOf(
  "featureId" to featureId,
  "operation" to operation,
  "amount" to amount,
  "spent" to spent,
  "reason" to reason,
  "balance" to balance,
  "unlimited" to unlimited,
)
internal fun FeatureInfo.Snapshot.toWire(): Map<String, Any?> = mapOf("identityGeneration" to identityGeneration.toString(), "revision" to revision.toString(),
  "state" to when(state) { FeatureInfo.State.Unknown -> "unknown"; FeatureInfo.State.Ready -> "ready"; FeatureInfo.State.Reconciling -> "reconciling" },
  "all" to all.mapValues { it.value.toWire() })
private fun JSONObject.positiveInt(key: String, defaultValue: Int): Int {
  if (!has(key) || isNull(key)) return defaultValue
  val value = get(key)
  if (value is Boolean || value !is Number) throw BridgeFailure("invalidArgument", "Expected a positive 32-bit integer for $key")
  val doubleValue = value.toDouble()
  if (!doubleValue.isFinite() || doubleValue % 1.0 != 0.0 || doubleValue < 1.0 || doubleValue > Int.MAX_VALUE.toDouble()) {
    throw BridgeFailure("invalidArgument", "Expected a positive 32-bit integer for $key")
  }
  return doubleValue.toInt()
}
private fun JSONObject.toMap(): Map<String, Any?> = keys().asSequence().associateWith { key -> jsonValue(get(key)) }
private fun jsonValue(value: Any?): Any? = when(value) {
  JSONObject.NULL -> null
  is JSONObject -> value.toMap()
  is JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
  else -> value
}
private fun JSONObject.strictNullableString(key: String): String? {
  if (!has(key) || isNull(key)) return null
  val raw = get(key)
  if (raw !is String) throw BridgeFailure("invalidArgument", "Expected a string for $key")
  return raw
}
private fun parseJsonObjectArg(raw: String, label: String): JsonObject =
  runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull()
    ?: throw BridgeFailure("invalidArgument", "Expected JSON object for $label")
private fun JsonObject.strictNullableString(key: String): String? {
  val element = this[key] ?: return null
  if (element is JsonNull) return null
  val primitive = element as? JsonPrimitive
  if (primitive == null || !primitive.isString) {
    throw BridgeFailure("invalidArgument", "Expected a string for $key")
  }
  return primitive.content
}
private fun JsonObject.strictNonNegativeLong(key: String): Long {
  val element = this[key] ?: throw BridgeFailure("invalidArgument", "Missing $key")
  if (element is JsonNull) throw BridgeFailure("invalidArgument", "Missing $key")
  val primitive = element as? JsonPrimitive
  if (primitive == null || primitive.isString || primitive.booleanOrNull != null) {
    throw BridgeFailure("invalidArgument", "Expected an integer for $key")
  }
  primitive.longOrNull?.let { value ->
    if (value < 0L) throw BridgeFailure("invalidArgument", "Expected a non-negative integer for $key")
    return value
  }
  val dbl = primitive.doubleOrNull
  if (dbl == null || !dbl.isFinite() || dbl % 1.0 != 0.0 || dbl < 0.0 || dbl > 9007199254740991.0) {
    throw BridgeFailure("invalidArgument", "Expected a non-negative whole integer for $key")
  }
  return dbl.toLong()
}
internal fun Map<String, Any?>.toWireJsonString(): String = encodeWireJsonElement(this).toString()
private fun encodeWireJsonElement(value: Any?): JsonElement = when (value) {
  null -> JsonNull
  is Boolean -> JsonPrimitive(value)
  is String -> JsonPrimitive(value)
  is Int -> JsonPrimitive(value)
  is Long -> JsonPrimitive(value)
  is Short -> JsonPrimitive(value)
  is Byte -> JsonPrimitive(value)
  is Double -> if (value.isFinite()) JsonPrimitive(value) else JsonNull
  is Float -> if (value.isFinite()) JsonPrimitive(value.toDouble()) else JsonNull
  is Number -> {
    val dbl = value.toDouble()
    if (dbl.isFinite()) JsonPrimitive(dbl) else JsonNull
  }
  is Map<*, *> -> {
    val entries = LinkedHashMap<String, JsonElement>(value.size)
    for ((k, v) in value) {
      if (k is String) entries[k] = encodeWireJsonElement(v)
    }
    JsonObject(entries)
  }
  is Iterable<*> -> JsonArray(value.map(::encodeWireJsonElement))
  else -> JsonPrimitive(value.toString())
}
private fun AppActionValue.toWire(): Any = when(this) {
  is AppActionValue.String -> value
  is AppActionValue.Int -> value
  is AppActionValue.Double -> value
  is AppActionValue.Bool -> value
}
internal fun NuxieDeepLinkResult?.webClaimOrNull(): WebClaimRedemptionResult? =
  (this as? NuxieDeepLinkResult.WebClaim)?.result

internal fun WebClaimRedemptionResult.toWire(): Map<String, Any?> = mapOf(
  "status" to status,
  "outcome" to outcome,
  "kind" to kind,
  "isWebSessionReturn" to isWebSessionReturn,
  "personId" to personId,
  "verifiedEmail" to verifiedEmail,
  "stripeCustomerId" to stripeCustomerId,
  "entitlements" to entitlements,
  "features" to features.mapValues { (_, access) ->
    mapOf("active" to access.active, "unlimited" to access.unlimited, "balance" to access.balance, "endsAtMs" to access.endsAtMillis)
  },
  "customerProperties" to customerProperties,
  "webContext" to webContext?.let { ctx ->
    mapOf(
      "experienceId" to ctx.experienceId,
      "productId" to ctx.productId,
      "returnScreen" to ctx.returnScreen,
      "quizAnswers" to ctx.quizAnswers.mapValues { (_, v) -> v.toWire() },
      "attribution" to ctx.attribution,
      "values" to ctx.values.mapValues { (_, v) -> v.toWire() },
    )
  },
  "authoredExperienceId" to authoredExperienceId,
  "returnRoute" to returnRoute,
  "returnParams" to returnParams,
  "returnMode" to returnMode?.wireValue,
  "persistedState" to persistedState,
  "sessionId" to sessionId,
  "cancelled" to cancelled,
)
internal fun WebSession.toWire(): Map<String, Any?> = mapOf(
  "sessionId" to sessionId,
  "sessionUrl" to sessionUrl,
  "expiresAtMs" to expiresAtMillis,
  "precreatedStripeSessionId" to precreatedStripeSessionId,
)
internal fun WebSessionStatus.toWire(): Map<String, Any?> = mapOf(
  "sessionId" to sessionId,
  "status" to status.wireValue,
  "authoredExperienceId" to authoredExperienceId,
  "targetRoute" to targetRoute,
  "returnRoute" to returnRoute,
  "returnParams" to returnParams,
  "returnMode" to returnMode?.wireValue,
  "persistedState" to persistedState,
  "claimToken" to claimToken,
  "completedAtMs" to completedAtMillis,
  "expiresAtMs" to expiresAtMillis,
)
private fun parseJsonElementValue(element: JsonElement, depth: Int, field: String): Any? {
  if (depth > 32) throw BridgeFailure("invalidArgument", "$field exceeds maximum JSON nesting depth")
  return when (element) {
    JsonNull -> null
    is JsonPrimitive -> {
      if (element.isString) return element.content
      element.booleanOrNull?.let { return it }
      element.longOrNull?.let { return it }
      val dbl = element.doubleOrNull
      if (dbl == null || !dbl.isFinite()) {
        throw BridgeFailure("invalidArgument", "$field must be finite")
      }
      if (dbl % 1.0 == 0.0 && dbl >= -9007199254740991.0 && dbl <= 9007199254740991.0) dbl.toLong() else dbl
    }
    is JsonArray -> element.mapIndexed { idx, item -> parseJsonElementValue(item, depth + 1, "$field[$idx]") }
    is JsonObject -> parseJsonElementMap(element, depth, field)
  }
}
private fun parseJsonElementMap(obj: JsonObject, depth: Int = 0, prefix: String = "persistedState"): Map<String, Any?> {
  if (depth > 32) throw BridgeFailure("invalidArgument", "$prefix exceeds maximum JSON nesting depth")
  val map = LinkedHashMap<String, Any?>(obj.size)
  for ((key, value) in obj) {
    map[key] = parseJsonElementValue(value, depth + 1, "$prefix.$key")
  }
  return map
}
internal fun parseWebSessionRequestJson(rawJson: String): WebSessionRequest {
  val input = parseJsonObjectArg(rawJson, "request")
  val authoredExperienceId = input.strictNullableString("authoredExperienceId")?.trim()?.takeIf { it.isNotEmpty() }
  val experienceId = input.strictNullableString("experienceId")?.trim()?.takeIf { it.isNotEmpty() }
  val experienceVersionId = input.strictNullableString("experienceVersionId")?.trim()?.takeIf { it.isNotEmpty() }
  val targetRoute = input.strictNullableString("targetRoute")?.trim()?.takeIf { it.isNotEmpty() }
  val targetQuery = input.strictNullableString("targetQuery")?.takeIf { it.isNotEmpty() }
  val productId = input.strictNullableString("productId")?.trim()?.takeIf { it.isNotEmpty() }
  val locale = input.strictNullableString("locale")?.trim()?.takeIf { it.isNotEmpty() }
  val customerEmail = input.strictNullableString("customerEmail")?.trim()?.takeIf { it.isNotEmpty() }

  val targetParams: Map<String, String>? = when (val raw = input["targetParams"]) {
    null, JsonNull -> null
    is JsonObject -> {
      val parsed = LinkedHashMap<String, String>(raw.size)
      for ((key, element) in raw) {
        val primitive = element as? JsonPrimitive
        if (key.isEmpty() || primitive == null || !primitive.isString) {
          throw BridgeFailure("invalidArgument", "targetParams entries must have non-empty keys and string values")
        }
        parsed[key] = primitive.content
      }
      parsed.ifEmpty { null }
    }
    else -> throw BridgeFailure("invalidArgument", "targetParams must be an object")
  }

  val persistedState: Map<String, Any?>? = when (val raw = input["persistedState"]) {
    null, JsonNull -> null
    is JsonObject -> parseJsonElementMap(raw).ifEmpty { null }
    else -> throw BridgeFailure("invalidArgument", "persistedState must be an object")
  }

  if (targetRoute == null && productId == null) {
    throw BridgeFailure("invalidArgument", "Either targetRoute or productId is required")
  }
  if (targetRoute != null && authoredExperienceId == null && experienceId == null) {
    throw BridgeFailure("invalidArgument", "authoredExperienceId or experienceId is required when targetRoute is specified")
  }

  return WebSessionRequest(
    authoredExperienceId = authoredExperienceId,
    experienceId = experienceId,
    experienceVersionId = experienceVersionId,
    targetRoute = targetRoute,
    targetParams = targetParams,
    targetQuery = targetQuery,
    persistedState = persistedState,
    productId = productId,
    locale = locale,
    customerEmail = customerEmail,
  )
}
