extends Node
## Native Nuxie client. Registered as the Nuxie autoload by the editor plugin.

signal status_changed(status: NuxieStatus)
signal identity_changed(identity: NuxieIdentity)
signal features_changed(snapshot: NuxieFeatureSnapshot)
signal app_action_received(action: NuxieAppAction)
signal web_claim_redeemed(result: NuxieWebClaimRedemption)
signal web_claim_failed(error: NuxieError)
signal error_received(error: NuxieError)

const Wire = preload("internal/wire.gd")
const Waiter = preload("internal/waiter.gd")
const SDK_VERSION := "0.12.0"
const CALLBACK_BUDGET := 128
const OPERATION_TIMEOUT_MS := 90000
const MAX_NUX_DRAINING_SESSIONS := 32
const MAX_NUX_RETAINED_GENERATIONS := 8
const NUX_DRAINING_TTL_MS := 10000
var _bridge: Object
var _platform_override: String = ""
var _status: NuxieStatus.Kind = NuxieStatus.Kind.UNCONFIGURED
var _last_error: NuxieError
var _session: String = ""
var _configuration: Dictionary = {}
var _controller: NuxiePurchaseController
var _pending: Dictionary = {}
var _checkout: Dictionary = {}
var _setup_waiter: RefCounted
var _shutdown_waiter: RefCounted
var _snapshot: Dictionary = {}
var _buffered: Dictionary = {}
var _customer: String = ""
var _identity_epoch: int = 0
var _identity_busy: bool = false
var _sequence: int = 0
var _nux_client_id: String = ""
var _nux_lifecycle_epoch: int = 0
var _nux_detaching: bool = false
var _nux_pending: Dictionary = {}
var _nux_sessions: Dictionary = {}
var _nux_draining_sessions: Dictionary = {}
var _nux_draining_order: Array[String] = []

func _enter_tree() -> void:
	_nux_detaching = false
	_nux_lifecycle_epoch += 1

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if Engine.has_singleton("NuxieGodot"):
		_bridge = Engine.get_singleton("NuxieGodot")

func _exit_tree() -> void:
	_nux_detaching = true
	_nux_lifecycle_epoch += 1
	var had_nux_activity := (not _nux_sessions.is_empty()) or (not _nux_pending.is_empty())
	var active_nux := _nux_sessions.values()
	_nux_sessions.clear()
	_nux_draining_sessions.clear()
	_nux_draining_order.clear()
	if _bridge != null and had_nux_activity:
		# Detach standalone bridge without calling nuxDismiss so persisted
		# checkpoints survive scene exit / app quit.
		_bridge.call("dispatch", JSON.stringify({"requestId": "detach-nux", "method": "nuxDetach", "arguments": {}}))
	_cancel_pending("sdkShutdown", "Nuxie runtime left the scene tree")
	_cancel_nux_pending("sdkShutdown", "Nuxie runtime left the scene tree")
	if _bridge != null and not _session.is_empty():
		_bridge.call("dispatch", JSON.stringify({"requestId": "detach", "method": "shutdown", "arguments": {"session": _session}}))
	_session = ""
	_checkout.clear()
	_controller = null
	for reg: Dictionary in active_nux:
		var handle: NuxPresentationHandle = reg.get("handle")
		if handle != null:
			handle._settle(NuxOutcome.dismissed("runtime_detached"))

func is_available() -> bool:
	if _bridge == null and Engine.has_singleton("NuxieGodot"):
		_bridge = Engine.get_singleton("NuxieGodot")
	if _bridge == null:
		return false
	# Android JNISingleton exposes Java methods through callp, not Object.has_method.
	if _bridge.has_method("has_java_method"):
		return _bridge.call("has_java_method", "dispatch") and _bridge.call("has_java_method", "pop_message")
	return _bridge.has_method("dispatch") and _bridge.has_method("pop_message")

func get_status() -> NuxieStatus:
	return NuxieStatus.new(_status, _last_error)

func get_feature_snapshot() -> NuxieFeatureSnapshot:
	return NuxieFeatureSnapshot.new(_snapshot, _customer)

func get_feature_state(feature_id: String) -> NuxieFeatureState:
	return get_feature_snapshot().select(feature_id)

func diagnose() -> Dictionary:
	var status_names := ["unconfigured", "configuring", "ready", "shutting_down", "failed"]
	var status_name: String = status_names[_status] if _status >= 0 and _status < status_names.size() else "unknown"
	var configured := _status == NuxieStatus.Kind.READY
	var platform := _platform_override if not _platform_override.is_empty() else OS.get_name()
	var all_features: Variant = _snapshot.get("all")
	var feature_count: int = all_features.size() if all_features is Dictionary else 0
	var hints: Array[String] = []
	if not is_available():
		hints.append("Native NuxieGodot plugin is unavailable on this platform; run on iOS or Android with the prepared addon enabled.")
	match _status:
		NuxieStatus.Kind.UNCONFIGURED:
			hints.append("Call await Nuxie.configure(options) before using cloud features.")
		NuxieStatus.Kind.CONFIGURING:
			hints.append("Nuxie.configure() is in progress; await completion before issuing commands.")
		NuxieStatus.Kind.SHUTTING_DOWN:
			hints.append("Nuxie.shutdown() is in progress; await completion before reconfiguring.")
		NuxieStatus.Kind.FAILED:
			if _last_error != null:
				hints.append("Last lifecycle error (%s): %s. Call await Nuxie.shutdown() before retrying configure()." % [_last_error.code, _last_error.message])
			else:
				hints.append("SDK is in failed state; call await Nuxie.shutdown() before retrying configure().")
		NuxieStatus.Kind.READY:
			if str(_snapshot.get("state", "unknown")) == "unknown":
				hints.append("Feature snapshot is still unknown; wait for features_changed or call await Nuxie.refresh_features().")
			if _customer.is_empty():
				hints.append("Identity has not hydrated yet; await Nuxie.get_identity().")
	return {
		"sdk_version": SDK_VERSION,
		"status": status_name,
		"configured": configured,
		"distinct_id": _customer,
		"feature_count": feature_count,
		"platform": platform,
		"hints": hints,
	}

func configure(options: NuxieOptions) -> NuxieResult:
	if options == null:
		return _failure("invalidArgument", "Options are required")
	if not is_available():
		return _failure("unsupportedPlatform", "Run a mobile player with the Nuxie native plugin enabled")
	var platform := _platform_override if not _platform_override.is_empty() else OS.get_name()
	var key := options.ios_api_key if platform == "iOS" else options.android_api_key
	if key.strip_edges().is_empty() or options.environment not in [0, 1] or options.log_level < 0 or options.log_level > 5 or options.billing == null:
		return _failure("invalidArgument", "Supply a platform public API key and valid options")
	var config := {"contract": 1, "apiKey": key, "environment": "development" if options.environment == NuxieOptions.EnvironmentKind.DEVELOPMENT else "production", "logLevel": ["warning", "debug", "info", "error", "none", "verbose"][options.log_level], "experiencesEnabled": options.experiences_enabled, "externalBilling": options.billing.controller != null, "purchaseHandlingMode": "observer" if options.billing.controller != null else "full"}
	if _status in [NuxieStatus.Kind.CONFIGURING, NuxieStatus.Kind.READY]:
		if config != _configuration or options.billing.controller != _controller:
			return _failure("alreadyConfigured", "Shutdown before changing configuration")
		if _status == NuxieStatus.Kind.READY:
			return NuxieResult.new()
		return _ack(await _setup_waiter.wait())
	if _status == NuxieStatus.Kind.SHUTTING_DOWN or not _session.is_empty():
		return _failure("lifecycleBusy", "Await shutdown before configuring again")
	_configuration = config.duplicate(true)
	_controller = options.billing.controller
	_session = Crypto.new().generate_random_bytes(16).hex_encode()
	config.session = _session
	var configuring_session := _session
	var configuring_epoch := _identity_epoch
	var hydrated_identity: NuxieIdentity
	_setup_waiter = Waiter.new()
	var setup := _setup_waiter
	_set_status(NuxieStatus.Kind.CONFIGURING)
	if _status != NuxieStatus.Kind.CONFIGURING or _session != configuring_session:
		var interrupted := _error_wire("sdkShutdown", "Configuration interrupted by lifecycle callback")
		setup.finish(interrupted)
		return _ack(interrupted)
	var response: Dictionary = await _request("configure", {"configuration": JSON.stringify(config)})
	if not response.has("error"):
		var data := Wire.object(response.get("result"))
		if data.get("contract") != 1 or data.get("session") != _session or not data.get("snapshot") is Dictionary or not Wire.snapshot(data.snapshot):
			response = _error_wire("incompatibleBridge", "Native configuration response does not match the addon")
		else:
			_admit(data.snapshot)
	if not response.has("error") and _status == NuxieStatus.Kind.CONFIGURING and _session == configuring_session:
		var identity := await _read_identity(true)
		if not identity.ok:
			response = {"error": identity.error.details.duplicate(true)}
			response.error.merge({"code": identity.error.code, "message": identity.error.message}, true)
		else:
			hydrated_identity = identity.value
	if _status == NuxieStatus.Kind.CONFIGURING and _session == configuring_session:
		if response.has("error"):
			_customer = ""
			_snapshot.clear()
			_buffered.clear()
		_set_status(NuxieStatus.Kind.FAILED if response.has("error") else NuxieStatus.Kind.READY, _error(response))
	if not response.has("error") and hydrated_identity != null and _session == configuring_session and _status == NuxieStatus.Kind.READY and _identity_epoch == configuring_epoch:
		identity_changed.emit(hydrated_identity)
		if _session == configuring_session and _status == NuxieStatus.Kind.READY and _identity_epoch == configuring_epoch:
			features_changed.emit(get_feature_snapshot())
	if not response.has("error") and (_session != configuring_session or _status != NuxieStatus.Kind.READY):
		response = _error_wire("sdkShutdown", "Configuration interrupted by lifecycle callback")
	setup.finish(response)
	return _ack(response)

func shutdown() -> NuxieResult:
	if _status == NuxieStatus.Kind.UNCONFIGURED:
		return NuxieResult.new()
	if _status == NuxieStatus.Kind.SHUTTING_DOWN:
		return _ack(await _shutdown_waiter.wait())
	_shutdown_waiter = Waiter.new()
	var shutdown_waiter := _shutdown_waiter
	_identity_epoch += 1
	_identity_busy = false
	_checkout.clear()
	_customer = ""
	_snapshot.clear()
	_buffered.clear()
	_set_status(NuxieStatus.Kind.SHUTTING_DOWN)
	features_changed.emit(get_feature_snapshot())
	_cancel_pending("sdkShutdown", "Nuxie is shutting down; retry durable usage with the same operation ID")
	var response: Dictionary = await _request("shutdown", {})
	# A lost reply can mean native teardown is still running or already done.
	# Native explicitly acknowledges both completed and already-absent setup.
	# An expired session alone says nothing about global SDK teardown.
	var detached := not response.has("error")
	if detached:
		_session = ""
		_configuration.clear()
		_controller = null
		response = {"result": null}
	_set_status(NuxieStatus.Kind.UNCONFIGURED if detached else NuxieStatus.Kind.FAILED, _error(response))
	shutdown_waiter.finish(response)
	return _ack(response)

func identify(customer_id: String, options: NuxieIdentityOptions = null) -> NuxieResult:
	if customer_id.strip_edges().is_empty():
		return _failure("invalidArgument", "Customer ID is required")
	if options == null:
		options = NuxieIdentityOptions.new()
	var props := {"properties": options.properties, "propertiesSetOnce": options.properties_set_once}
	if not Wire.valid_json(props):
		return _failure("invalidArgument", "Identity properties must be finite JSON values")
	return await _change_identity("identify", {"customerId": customer_id, "properties": JSON.stringify(props)})

func reset() -> NuxieResult:
	return await _change_identity("reset", {})

func _change_identity(method: String, arguments: Dictionary) -> NuxieResult:
	if _status != NuxieStatus.Kind.READY or _identity_busy:
		return _failure("lifecycleBusy", "Configure first and await any preceding identity change")
	_identity_busy = true
	_identity_epoch += 1
	var epoch := _identity_epoch
	_customer = ""
	_buffered.clear()
	var prior := _snapshot.duplicate(true)
	_snapshot = {"state": "unknown", "all": {}, "identityGeneration": prior.get("identityGeneration", "0"), "revision": prior.get("revision", "0")}
	features_changed.emit(get_feature_snapshot())
	if epoch != _identity_epoch or _status != NuxieStatus.Kind.READY:
		return _failure("identityChanged", "Identity change interrupted by lifecycle callback")
	var response: Dictionary = await _request(method, arguments)
	if epoch != _identity_epoch:
		return _failure("identityChanged", "Identity operation was superseded")
	_identity_busy = false
	if not response.has("error"):
		var data := Wire.object(response.get("result"))
		if not Wire.snapshot(data):
			response = _error_wire("invalidResponse", "Invalid identity snapshot")
		else:
			_snapshot.clear()
			_admit(data)
			if epoch != _identity_epoch:
				return _failure("identityChanged", "Identity changed during state notification")
			if not _buffered.is_empty():
				_admit(_buffered)
	if epoch != _identity_epoch:
		return _failure("identityChanged", "Identity changed during state notification")
	if not response.has("error"):
		var identity := await get_identity()
		if not identity.ok:
			return NuxieResult.new(identity.error)
	else:
		_buffered.clear()
	return _ack(response)

func get_identity() -> NuxieIdentityResult:
	return await _read_identity()

func _read_identity(during_setup: bool = false) -> NuxieIdentityResult:
	var epoch := _identity_epoch
	var response: Dictionary
	if during_setup:
		response = await _request("getIdentity", {})
	else:
		response = await _command("getIdentity", {})
	if epoch != _identity_epoch:
		return NuxieIdentityResult.new(null, NuxieError.new("identityChanged", "Identity changed during this query"))
	var failure := _error(response)
	var data := Wire.object(response.get("result"))
	if failure == null and not Wire.identity(data):
		failure = NuxieError.new("invalidResponse", "Invalid native identity")
	if failure != null:
		return NuxieIdentityResult.new(null, failure)
	_customer = data.distinctId
	if not during_setup:
		identity_changed.emit(NuxieIdentity.new(data))
	if epoch != _identity_epoch:
		return NuxieIdentityResult.new(null, NuxieError.new("identityChanged", "Identity changed during notification"))
	if not _buffered.is_empty():
		var buffered := _buffered.duplicate(true)
		_buffered.clear()
		_admit(buffered)
	elif not during_setup:
		features_changed.emit(get_feature_snapshot())
	if epoch != _identity_epoch:
		return NuxieIdentityResult.new(null, NuxieError.new("identityChanged", "Identity changed during feature notification"))
	return NuxieIdentityResult.new(NuxieIdentity.new(data))

func trigger(event_name: String, properties: Dictionary = {}) -> NuxieResult:
	if event_name.strip_edges().is_empty() or not Wire.valid_json(properties):
		return _failure("invalidArgument", "Supply an event name and finite JSON properties")
	return _ack(await _command("trigger", {"event": event_name, "properties": JSON.stringify(properties)}))

func dismiss() -> NuxieResult:
	return _ack(await _command("dismiss", {}))

func navigate(url: String) -> NuxieResult:
	if url.strip_edges().is_empty():
		return _failure("invalidArgument", "Navigation URL is required")
	return _ack(await _command("navigate", {"url": url}))

func can_handle_web_claim_url(url: String, claim_query_parameter: String = "") -> NuxieBoolResult:
	if url.strip_edges().is_empty():
		return NuxieBoolResult.new(false)
	if not is_available():
		return NuxieBoolResult.new(false, NuxieError.new("unsupportedPlatform", "Run a mobile player with the Nuxie native plugin enabled"))
	var opts := {}
	if not claim_query_parameter.strip_edges().is_empty():
		opts["claimQueryParameter"] = claim_query_parameter.strip_edges()
	var response: Dictionary = await _request("canHandleWebClaimUrl", {"url": url, "options": JSON.stringify(opts)})
	var failure := _error(response)
	if failure != null:
		return NuxieBoolResult.new(false, failure)
	var data := Wire.object(response.get("result"))
	if not data.get("canHandle") is bool:
		return NuxieBoolResult.new(false, NuxieError.new("invalidResponse", "Invalid canHandleWebClaimUrl response"))
	return NuxieBoolResult.new(bool(data.canHandle))

func handle_deep_link(url: String, claim_query_parameter: String = "") -> NuxieWebClaimResult:
	if url.strip_edges().is_empty():
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidArgument", "Deep link URL is required"))
	var opts := {}
	if not claim_query_parameter.strip_edges().is_empty():
		opts["claimQueryParameter"] = claim_query_parameter.strip_edges()
	var epoch := _identity_epoch
	var response: Dictionary = await _command("handleDeepLink", {"url": url, "options": JSON.stringify(opts)})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during handle_deep_link")
	if failure != null:
		return NuxieWebClaimResult.new(null, failure)
	var envelope := Wire.object(response.get("result"))
	if not envelope.has("result"):
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidResponse", "Invalid web claim envelope"))
	var inner: Variant = envelope.get("result")
	if inner == null:
		return NuxieWebClaimResult.new(null)
	if not inner is Dictionary or not Wire.web_claim_redemption(inner):
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidResponse", "Invalid web claim redemption payload"))
	return NuxieWebClaimResult.new(NuxieWebClaimRedemption.new(inner))

func handle_intent(claim_query_parameter: String = "") -> NuxieWebClaimResult:
	var opts := {}
	if not claim_query_parameter.strip_edges().is_empty():
		opts["claimQueryParameter"] = claim_query_parameter.strip_edges()
	var epoch := _identity_epoch
	var response: Dictionary = await _command("handleIntent", {"options": JSON.stringify(opts)})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during handle_intent")
	if failure != null:
		return NuxieWebClaimResult.new(null, failure)
	var envelope := Wire.object(response.get("result"))
	if not envelope.has("result"):
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidResponse", "Invalid web claim envelope"))
	var inner: Variant = envelope.get("result")
	if inner == null:
		return NuxieWebClaimResult.new(null)
	if not inner is Dictionary or not Wire.web_claim_redemption(inner):
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidResponse", "Invalid web claim redemption payload"))
	return NuxieWebClaimResult.new(NuxieWebClaimRedemption.new(inner))

func redeem_web_claim_url(url: String, claim_query_parameter: String = "") -> NuxieWebClaimResult:
	if url.strip_edges().is_empty():
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidArgument", "Claim URL is required"))
	var opts := {}
	if not claim_query_parameter.strip_edges().is_empty():
		opts["claimQueryParameter"] = claim_query_parameter.strip_edges()
	var epoch := _identity_epoch
	var response: Dictionary = await _command("redeemWebClaimUrl", {"url": url, "options": JSON.stringify(opts)})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during redeem_web_claim_url")
	var data := Wire.object(response.get("result"))
	if failure == null and not Wire.web_claim_redemption(data):
		failure = NuxieError.new("invalidResponse", "Invalid web claim redemption payload")
	return NuxieWebClaimResult.new(NuxieWebClaimRedemption.new(data) if failure == null else null, failure)

func redeem_web_claim_token(token: String) -> NuxieWebClaimResult:
	if token.strip_edges().is_empty():
		return NuxieWebClaimResult.new(null, NuxieError.new("invalidArgument", "Claim token is required"))
	var epoch := _identity_epoch
	var response: Dictionary = await _command("redeemWebClaimToken", {"token": token})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during redeem_web_claim_token")
	var data := Wire.object(response.get("result"))
	if failure == null and not Wire.web_claim_redemption(data):
		failure = NuxieError.new("invalidResponse", "Invalid web claim redemption payload")
	return NuxieWebClaimResult.new(NuxieWebClaimRedemption.new(data) if failure == null else null, failure)

func prepare_web_session(request: NuxieWebSessionRequest) -> NuxieWebSessionResult:
	var payload := _serialize_web_session_request(request)
	if payload.is_empty():
		return NuxieWebSessionResult.new(null, NuxieError.new("invalidArgument", "Web session request requires target_route (with authored_experience_id or experience_id) or product_id, string target_params, and valid JSON persisted_state"))
	var epoch := _identity_epoch
	var response: Dictionary = await _command("prepareWebSession", {"request": _stringify_nux_json(payload)})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during prepare_web_session")
	var data := Wire.object(response.get("result"))
	if failure == null and not Wire.web_session(data):
		failure = NuxieError.new("invalidResponse", "Invalid web session payload")
	return NuxieWebSessionResult.new(NuxieWebSession.new(data) if failure == null else null, failure)

func open_web_session(session_or_request: Variant) -> NuxieWebSessionResult:
	if session_or_request is NuxieWebSession:
		var session: NuxieWebSession = session_or_request
		var payload := {
			"sessionId": session.session_id.strip_edges(),
			"sessionUrl": session.session_url.strip_edges(),
			"expiresAtMs": session.expires_at_ms,
			"precreatedStripeSessionId": session.precreated_stripe_session_id,
		}
		if not Wire.web_session(payload):
			return NuxieWebSessionResult.new(null, NuxieError.new("invalidArgument", "Web session requires session_id, session_url, and non-negative expires_at_ms"))
		var epoch := _identity_epoch
		var response: Dictionary = await _command("openWebSession", {"webSession": JSON.stringify(payload)})
		var failure := _error(response)
		if epoch != _identity_epoch:
			failure = NuxieError.new("identityChanged", "Identity changed during open_web_session")
		var data := Wire.object(response.get("result"))
		if failure == null and not Wire.web_session(data):
			failure = NuxieError.new("invalidResponse", "Invalid web session payload")
		return NuxieWebSessionResult.new(NuxieWebSession.new(data) if failure == null else null, failure)
	if session_or_request is NuxieWebSessionRequest:
		var payload := _serialize_web_session_request(session_or_request)
		if payload.is_empty():
			return NuxieWebSessionResult.new(null, NuxieError.new("invalidArgument", "Web session request requires target_route (with authored_experience_id or experience_id) or product_id, string target_params, and valid JSON persisted_state"))
		var epoch := _identity_epoch
		var response: Dictionary = await _command("openWebSession", {"request": _stringify_nux_json(payload)})
		var failure := _error(response)
		if epoch != _identity_epoch:
			failure = NuxieError.new("identityChanged", "Identity changed during open_web_session")
		var data := Wire.object(response.get("result"))
		if failure == null and not Wire.web_session(data):
			failure = NuxieError.new("invalidResponse", "Invalid web session payload")
		return NuxieWebSessionResult.new(NuxieWebSession.new(data) if failure == null else null, failure)
	return NuxieWebSessionResult.new(null, NuxieError.new("invalidArgument", "open_web_session requires a NuxieWebSession or NuxieWebSessionRequest"))

func get_web_session_status(session_id: String) -> NuxieWebSessionStatusResult:
	var normalized_id := session_id.strip_edges()
	if normalized_id.is_empty():
		return NuxieWebSessionStatusResult.new(null, NuxieError.new("invalidArgument", "Session ID is required"))
	var epoch := _identity_epoch
	var response: Dictionary = await _command("getWebSessionStatus", {"sessionId": normalized_id})
	var failure := _error(response)
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during get_web_session_status")
	var data := Wire.object(response.get("result"))
	if failure == null and (not Wire.web_session_status(data) or str(data.get("sessionId", "")).strip_edges() != normalized_id):
		failure = NuxieError.new("invalidResponse", "Invalid web session status payload")
	return NuxieWebSessionStatusResult.new(NuxieWebSessionStatus.new(data) if failure == null else null, failure)

func reconcile_pending_web_session() -> NuxieResult:
	var epoch := _identity_epoch
	var response: Dictionary = await _command("reconcilePendingWebSession", {})
	if epoch != _identity_epoch:
		return _failure("identityChanged", "Identity changed during reconcile_pending_web_session")
	return _ack(response)

func _serialize_web_session_request(request: NuxieWebSessionRequest) -> Dictionary:
	if request == null:
		return {}
	if not Wire.valid_string_map(request.target_params, true):
		return {}
	if not Wire.valid_json(request.persisted_state):
		return {}
	var payload := {}
	if not request.authored_experience_id.strip_edges().is_empty():
		payload["authoredExperienceId"] = request.authored_experience_id.strip_edges()
	if not request.experience_id.strip_edges().is_empty():
		payload["experienceId"] = request.experience_id.strip_edges()
	if not request.experience_version_id.strip_edges().is_empty():
		payload["experienceVersionId"] = request.experience_version_id.strip_edges()
	if not request.target_route.strip_edges().is_empty():
		payload["targetRoute"] = request.target_route.strip_edges()
	if not request.target_params.is_empty():
		payload["targetParams"] = request.target_params.duplicate(true)
	if not request.target_query.is_empty():
		payload["targetQuery"] = request.target_query
	if not request.persisted_state.is_empty():
		payload["persistedState"] = request.persisted_state.duplicate(true)
	if not request.product_id.strip_edges().is_empty():
		payload["productId"] = request.product_id.strip_edges()
	if not request.locale.strip_edges().is_empty():
		payload["locale"] = request.locale.strip_edges()
	if not request.customer_email.strip_edges().is_empty():
		payload["customerEmail"] = request.customer_email.strip_edges()
	return payload if Wire.web_session_request(payload) else {}

func refresh_features() -> NuxieResult:
	return _ack(await _command("refreshFeatures", {}))

func check_feature(feature_id: String, query: NuxieFeatureQuery = null) -> NuxieFeatureResult:
	if query == null:
		query = NuxieFeatureQuery.new()
	if feature_id.strip_edges().is_empty() or query.required_balance < 1 or query.required_balance > Wire.MAX_INT32:
		return NuxieFeatureResult.new(null, NuxieError.new("invalidArgument", "Invalid feature query"))
	var epoch := _identity_epoch
	var response: Dictionary = await _command("hasFeature", {"featureId": feature_id, "options": JSON.stringify({"requiredBalance": query.required_balance, "refresh": query.refresh})})
	var failure := _error(response)
	var data := Wire.object(response.get("result"))
	if epoch != _identity_epoch:
		failure = NuxieError.new("identityChanged", "Identity changed during feature query")
	elif failure == null and not Wire.access(data):
		failure = NuxieError.new("invalidResponse", "Invalid feature access response")
	return NuxieFeatureResult.new(NuxieFeatureAccess.new(data) if failure == null else null, failure)

func spend_feature(feature_id: String, command: NuxieFeatureCommand) -> NuxieUsageResult:
	if feature_id.strip_edges().is_empty() or command == null or command.operation.strip_edges().is_empty() or command.amount < 1 or command.amount > Wire.MAX_INT32:
		return NuxieUsageResult.new(null, NuxieError.new("invalidArgument", "Feature, durable operation ID and positive integer amount are required"))
	var operation := command.operation
	var amount := command.amount
	var response: Dictionary = await _command("spendFeature", {"featureId": feature_id, "options": JSON.stringify({"operation": operation, "amount": amount})})
	var failure := _error(response)
	var data := Wire.object(response.get("result"))
	if failure == null and not Wire.receipt(data, feature_id, operation, amount):
		failure = NuxieError.new("invalidResponse", "Receipt did not match the requested operation; retry the same ID")
	return NuxieUsageResult.new(NuxieUsageReceipt.new(data) if failure == null else null, failure)

func _command(method: String, arguments: Dictionary) -> Dictionary:
	if _status != NuxieStatus.Kind.READY or _identity_busy:
		return _error_wire("notConfigured", "Configure and await identity changes before using this command")
	return await _request(method, arguments)

func _request(method: String, arguments: Dictionary) -> Dictionary:
	_sequence += 1
	var id := "%s:%d" % [_session, _sequence]
	var waiter := Waiter.new()
	waiter.method = method
	waiter.deadline = Time.get_ticks_msec() + OPERATION_TIMEOUT_MS
	_pending[id] = waiter
	arguments = arguments.duplicate(true)
	arguments.session = _session
	_bridge.call("dispatch", JSON.stringify({"requestId": id, "method": method, "arguments": arguments}))
	return await waiter.wait()

func _process(_delta: float) -> void:
	if is_available():
		for _index in CALLBACK_BUDGET:
			var raw: Variant = _bridge.call("pop_message")
			if raw == null or raw == "":
				break
			_receive(raw)
	for checkout_id: String in _checkout.keys():
		if _checkout[checkout_id] <= Time.get_unix_time_from_system() * 1000:
			_checkout.erase(checkout_id)
	var now := Time.get_ticks_msec()
	_prune_nux_draining(now)
	for id: String in _pending.keys():
		if _pending.has(id) and _pending[id].deadline <= now:
			var waiter: RefCounted = _pending[id]
			_pending.erase(id)
			waiter.finish(_error_wire("operationTimeout", "Native operation timed out; durable usage may have completed. Retry the same operation ID."))
	for id: String in _nux_pending.keys():
		if _nux_pending.has(id) and _nux_pending[id].deadline <= now:
			var waiter: RefCounted = _nux_pending[id]
			_nux_pending.erase(id)
			waiter.finish(_error_wire("operationTimeout", "Standalone Nux native operation timed out."))

func _receive(raw: Variant) -> void:
	var envelope := Wire.object(raw)
	if envelope.has("requestId"):
		var id: Variant = envelope.requestId
		if not id is String:
			return
		var waiter: RefCounted = null
		if _pending.has(id):
			waiter = _pending[id]
			_pending.erase(id)
		elif _nux_pending.has(id):
			waiter = _nux_pending[id]
			_nux_pending.erase(id)
		else:
			return
		if not envelope.has("result") and not envelope.has("error"):
			envelope = _error_wire("invalidResponse", "Native response omitted its result")
		waiter.finish(envelope)
		return
	if envelope.get("standalone", false) == true:
		_receive_standalone(envelope)
		return
	if envelope.get("session") != _session or _session.is_empty() or _status == NuxieStatus.Kind.SHUTTING_DOWN:
		return
	var payload := Wire.object(envelope.get("payload"))
	match envelope.get("name"):
		"features":
			if _identity_busy:
				if Wire.snapshot(payload) and (_buffered.is_empty() or _newer(payload, _buffered)):
					_buffered = payload.duplicate(true)
			else:
				_admit(payload)
		"appAction":
			if payload.get("name") is String and payload.get("experience") is Dictionary:
				app_action_received.emit(NuxieAppAction.new(payload))
		"webClaimRedeemed":
			if _status != NuxieStatus.Kind.READY or _identity_busy or _customer.is_empty():
				return
			var current_gen: Variant = _snapshot.get("identityGeneration")
			var event_gen: Variant = payload.get("identityGeneration")
			if not Wire.decimal(current_gen) or not Wire.decimal(event_gen):
				return
			if Wire.compare(event_gen, current_gen) < 0:
				return
			if Wire.web_claim_redemption(payload):
				web_claim_redeemed.emit(NuxieWebClaimRedemption.new(payload))
		"webClaimFailed":
			if _status != NuxieStatus.Kind.READY or _identity_busy or _customer.is_empty():
				return
			var current_fail_gen: Variant = _snapshot.get("identityGeneration")
			var event_fail_gen: Variant = payload.get("identityGeneration")
			if not Wire.decimal(current_fail_gen) or not Wire.decimal(event_fail_gen):
				return
			if Wire.compare(event_fail_gen, current_fail_gen) < 0:
				return
			if Wire.web_funnel_error(payload):
				var details := payload.duplicate(true)
				details.erase("identityGeneration")
				web_claim_failed.emit(NuxieError.new(str(details.get("code", "nativeError")), str(details.get("message", "Web claim redemption failed")), details))
		"purchase", "restore":
			_checkout_request(envelope.name, payload)

func _admit(data: Dictionary) -> void:
	if not Wire.snapshot(data):
		error_received.emit(NuxieError.new("invalidResponse", "Invalid feature snapshot"))
		return
	if _customer.is_empty():
		if _buffered.is_empty() or _newer(data, _buffered):
			_buffered = data.duplicate(true)
		return
	if not _snapshot.is_empty() and not _newer(data, _snapshot):
		return
	_snapshot = data.duplicate(true)
	if _status != NuxieStatus.Kind.CONFIGURING:
		features_changed.emit(get_feature_snapshot())

func _newer(a: Dictionary, b: Dictionary) -> bool:
	var generation := Wire.compare(a.identityGeneration, b.identityGeneration)
	return generation > 0 or (generation == 0 and Wire.compare(a.revision, b.revision) > 0)

func _checkout_request(kind: String, payload: Dictionary) -> void:
	var id: Variant = payload.get("requestId")
	if not id is String or id.is_empty() or _checkout.has(id):
		return
	var deadline: float = payload.get("deadlineMs", 0)
	if deadline <= Time.get_unix_time_from_system() * 1000:
		return
	_checkout[id] = deadline
	var session := _session
	var result: Variant
	if _controller == null:
		result = NuxiePurchaseResult.failed("External checkout controller unavailable") if kind == "purchase" else NuxieRestoreResult.failed("External checkout controller unavailable")
	elif kind == "purchase":
		result = await _controller.purchase(NuxieStoreProduct.new(Wire.object(payload.get("product"))))
	else:
		result = await _controller.restore()
	if session != _session or _status == NuxieStatus.Kind.SHUTTING_DOWN or deadline <= Time.get_unix_time_from_system() * 1000:
		return
	var valid := result is NuxiePurchaseResult if kind == "purchase" else result is NuxieRestoreResult
	var output: Dictionary = result._to_wire() if valid else {"type": "failed", "message": "Controller returned an invalid result"}
	await _request("completePurchase" if kind == "purchase" else "completeRestore", {"requestId": id, "result": JSON.stringify(output)})

func _cancel_pending(code: String, message: String) -> void:
	var pending := _pending.values()
	_pending.clear()
	for waiter: RefCounted in pending:
		waiter.finish(_error_wire(code, message))

func _cancel_nux_pending(code: String, message: String) -> void:
	var pending := _nux_pending.values()
	_nux_pending.clear()
	for waiter: RefCounted in pending:
		waiter.finish(_error_wire(code, message))

func _set_status(kind: NuxieStatus.Kind, failure: NuxieError = null) -> void:
	_status = kind
	_last_error = failure
	status_changed.emit(get_status())

func _error_wire(code: String, message: String) -> Dictionary:
	return {"error": {"code": code, "message": message}}

func _error(response: Dictionary) -> NuxieError:
	if not response.has("error"):
		return null
	var value := Wire.object(response.error)
	return NuxieError.new(str(value.get("code", "nativeError")), str(value.get("message", "Native operation failed")), value)

func _ack(response: Dictionary) -> NuxieResult:
	return NuxieResult.new(_error(response))

func _failure(code: String, message: String) -> NuxieResult:
	return NuxieResult.new(NuxieError.new(code, message))

## Zero-cloud standalone Nux runtime methods (do not require Nuxie.configure).

func _stringify_nux_json(data: Variant) -> String:
	return JSON.stringify(data, "", true, true)

func _make_nux_handler_snapshot(
	send_map: Dictionary,
	source_map: Dictionary,
	use_default_app_adapter: bool,
	store_mode: NuxStoreConfig.Mode,
	store_wire_mode: String,
	store_delegate: NuxStoreDelegate
) -> Dictionary:
	return {
		"send_handlers": send_map,
		"source_handlers": source_map,
		"use_default_app_adapter": use_default_app_adapter,
		"store_mode": store_mode,
		"store_wire_mode": store_wire_mode,
		"store_delegate": store_delegate,
	}

func nux_preload(source: NuxSource) -> NuxieResult:
	if source == null:
		return _failure("invalidArgument", "NuxSource is required")
	if _nux_detaching:
		return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
	if not is_available():
		return _failure("unsupportedPlatform", "Run a mobile player with the Nuxie native plugin enabled")
	var validation := source._validate()
	if validation != null:
		return NuxieResult.new(validation)
	return _ack(await _request_standalone("nuxPreload", {"sourceJson": _stringify_nux_json(source._to_wire())}))

func nux_present(source: NuxSource, configuration: NuxConfiguration = null) -> NuxPresentResult:
	if source == null:
		return NuxPresentResult.new(null, NuxieError.new("invalidArgument", "NuxSource is required"))
	if _nux_detaching:
		return NuxPresentResult.new(null, NuxieError.new("sdkShutdown", "Nuxie runtime is detaching from the scene tree"))
	if not is_available():
		return NuxPresentResult.new(null, NuxieError.new("unsupportedPlatform", "Run a mobile player with the Nuxie native plugin enabled"))
	var validation := source._validate()
	if validation != null:
		return NuxPresentResult.new(null, validation)
	var cfg := configuration if configuration != null else NuxConfiguration.new()
	if cfg.presentation_mode == NuxConfiguration.PresentationMode.INLINE_ONLY:
		return NuxPresentResult.new(
			null,
			NuxieError.new("unsupportedOperation", "Godot standalone Nux only supports modal presentation (AUTOMATIC or NATIVE_MODALS)")
		)
	var store_cfg := cfg.store if cfg.store != null else NuxStoreConfig.native_default()
	var store_mode := store_cfg.mode
	var store_wire_mode := store_cfg._wire_mode()
	var store_delegate := store_cfg.delegate
	if store_mode == NuxStoreConfig.Mode.CUSTOM and store_delegate == null:
		return NuxPresentResult.new(null, NuxieError.new("invalidArgument", "Custom store mode requires a NuxStoreDelegate"))
	var res_err := _validate_value_map(cfg.resources)
	if res_err != null:
		return NuxPresentResult.new(null, res_err)
	var args_err := _validate_value_map(cfg.start_arguments)
	if args_err != null:
		return NuxPresentResult.new(null, args_err)

	var session_id := Crypto.new().generate_random_bytes(16).hex_encode()
	var send_map := _normalize_extern_handlers(cfg.send_handlers)
	var source_map := _normalize_extern_handlers(cfg.source_handlers)
	var initial_snapshot := _make_nux_handler_snapshot(
		send_map,
		source_map,
		cfg.use_default_app_adapter,
		store_mode,
		store_wire_mode,
		store_delegate
	)
	var handlers_box := {
		"current_generation": 0,
		"next_generation": 0,
		"generations": {0: initial_snapshot},
		"generation_retired_at": {},
		"pending_generations": {},
		"updating": false,
		"update_waiters": [],
	}

	var handle := NuxPresentationHandle.new(
		session_id,
		func(resources: Dictionary) -> NuxieResult:
			if _nux_detaching:
				return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
			var err := _validate_value_map(resources)
			if err != null:
				return NuxieResult.new(err)
			return _ack(await _request_standalone("nuxUpdateResources", {
				"sessionId": session_id,
				"resourcesJson": _stringify_nux_json(NuxValue.encode_map(resources)),
			})),
		func(mode: NuxConfiguration.ColorSchemeMode) -> NuxieResult:
			if _nux_detaching:
				return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
			var scheme: String = ["system", "light", "dark"][mode]
			return _ack(await _request_standalone("nuxSetColorScheme", {
				"sessionId": session_id,
				"colorScheme": scheme,
			})),
		func(next_send: Variant, next_source: Variant, next_app: Variant, next_store: NuxStoreConfig) -> NuxieResult:
			if _nux_detaching:
				return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
			var has_store_override := next_store != null
			var override_store_mode := next_store.mode if has_store_override else NuxStoreConfig.Mode.DEFAULT
			var override_store_wire_mode := next_store._wire_mode() if has_store_override else "default"
			var override_store_delegate := next_store.delegate if has_store_override else null
			if has_store_override and override_store_mode == NuxStoreConfig.Mode.CUSTOM and override_store_delegate == null:
				return _failure("invalidArgument", "Custom store mode requires a NuxStoreDelegate")
			var normalized_next_send: Variant = _normalize_extern_handlers(next_send) if next_send is Dictionary else null
			var normalized_next_source: Variant = _normalize_extern_handlers(next_source) if next_source is Dictionary else null
			while handlers_box["updating"]:
				var gate := Waiter.new()
				handlers_box["update_waiters"].append(gate)
				await gate.wait()
			if _nux_detaching:
				return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
			if not _nux_sessions.has(session_id):
				return NuxieResult.new()
			var current_snapshot: Dictionary = handlers_box["generations"][handlers_box["current_generation"]]
			var resolved_send: Dictionary = normalized_next_send if normalized_next_send is Dictionary else current_snapshot["send_handlers"]
			var resolved_source: Dictionary = normalized_next_source if normalized_next_source is Dictionary else current_snapshot["source_handlers"]
			var resolved_app: bool = next_app if next_app is bool else current_snapshot["use_default_app_adapter"]
			var resolved_store_mode: NuxStoreConfig.Mode = override_store_mode if has_store_override else current_snapshot["store_mode"]
			var resolved_store_wire_mode: String = override_store_wire_mode if has_store_override else current_snapshot["store_wire_mode"]
			var resolved_store_delegate: NuxStoreDelegate = override_store_delegate if has_store_override else current_snapshot["store_delegate"]
			var next_gen: int = int(handlers_box["next_generation"]) + 1
			handlers_box["next_generation"] = next_gen
			var next_snapshot := _make_nux_handler_snapshot(
				resolved_send,
				resolved_source,
				resolved_app,
				resolved_store_mode,
				resolved_store_wire_mode,
				resolved_store_delegate
			)
			handlers_box["pending_generations"][next_gen] = next_snapshot
			handlers_box["updating"] = true
			var handlers_payload := {
				"handlerGeneration": next_gen,
				"sendKeys": _encode_extern_keys(resolved_send),
				"sourceKeys": _encode_extern_keys(resolved_source),
				"useDefaultAppAdapter": resolved_app,
				"storeMode": resolved_store_wire_mode,
			}
			var response: Dictionary = await _request_standalone("nuxUpdateHandlers", {
				"sessionId": session_id,
				"handlersJson": _stringify_nux_json(handlers_payload),
			})
			var result := _ack(response)
			handlers_box["pending_generations"].erase(next_gen)
			if result.ok and (_nux_sessions.has(session_id) or _nux_draining_sessions.has(session_id)):
				var now_ticks := Time.get_ticks_msec()
				var retired_map: Dictionary = handlers_box["generation_retired_at"]
				for existing_gen: int in handlers_box["generations"].keys():
					if existing_gen < next_gen and not retired_map.has(existing_gen):
						retired_map[existing_gen] = now_ticks + NUX_DRAINING_TTL_MS
				handlers_box["generations"][next_gen] = next_snapshot
				handlers_box["current_generation"] = next_gen
				_prune_nux_generations(handlers_box, now_ticks)
			handlers_box["updating"] = false
			var pending_waiters: Array = handlers_box["update_waiters"].duplicate()
			handlers_box["update_waiters"].clear()
			for gate: RefCounted in pending_waiters:
				gate.finish({})
			return result,
		func(reason: String) -> NuxieResult:
			if _nux_detaching:
				return _failure("sdkShutdown", "Nuxie runtime is detaching from the scene tree")
			var args := {"sessionId": session_id}
			if not reason.is_empty():
				args["reason"] = reason
			return _ack(await _request_standalone("nuxDismiss", args)),
	)

	_nux_sessions[session_id] = {
		"handle": handle,
		"box": handlers_box,
		"on_outcome": cfg.on_outcome,
	}

	var start_payload := {
		"sessionId": session_id,
		"source": source._to_wire(),
		"resources": NuxValue.encode_map(cfg.resources),
		"startArguments": NuxValue.encode_map(cfg.start_arguments),
		"presentationMode": ["automatic", "inline_only", "native_modals"][cfg.presentation_mode],
		"colorScheme": ["system", "light", "dark"][cfg.color_scheme],
		"useDefaultAppAdapter": cfg.use_default_app_adapter,
		"storeMode": store_wire_mode,
		"sendKeys": _encode_extern_keys(send_map),
		"sourceKeys": _encode_extern_keys(source_map),
	}
	if not cfg.start_event.is_empty():
		start_payload["startEvent"] = cfg.start_event
	if not cfg.persistence_path.is_empty():
		start_payload["persistencePath"] = NuxSource._resolve_native_path(cfg.persistence_path)

	var response: Dictionary = await _request_standalone("nuxPresent", {"startPayloadJson": _stringify_nux_json(start_payload)})
	var failure := _error(response)
	if failure != null:
		_nux_sessions.erase(session_id)
		if failure.code == "operationTimeout" and not _nux_detaching and is_available():
			# Reconcile any native presentation that succeeded despite the reply timeout
			# without affecting unrelated active sessions.
			_bridge.call("dispatch", _stringify_nux_json({
				"requestId": "timeout-dismiss:" + session_id,
				"method": "nuxDismiss",
				"arguments": {"sessionId": session_id, "reason": "present_timeout"},
			}))
		return NuxPresentResult.new(null, failure)
	return NuxPresentResult.new(handle, null)

func _request_standalone(method: String, arguments: Dictionary) -> Dictionary:
	if _nux_client_id.is_empty():
		_nux_client_id = Crypto.new().generate_random_bytes(8).hex_encode()
	_sequence += 1
	var id := "nux:%s:%d" % [_nux_client_id, _sequence]
	var waiter := Waiter.new()
	waiter.method = method
	waiter.deadline = Time.get_ticks_msec() + OPERATION_TIMEOUT_MS
	_nux_pending[id] = waiter
	_bridge.call("dispatch", _stringify_nux_json({"requestId": id, "method": method, "arguments": arguments.duplicate(true)}))
	return await waiter.wait()

func _receive_standalone(envelope: Dictionary) -> void:
	var payload := Wire.object(envelope.get("payload"))
	match envelope.get("name"):
		"nuxOutcome":
			_handle_nux_outcome(payload)
		"nuxExternCall":
			_handle_nux_extern_call(payload)
		"nuxStoreRequest":
			_handle_nux_store_request(payload)

func _prune_nux_draining(now_ticks_ms: int) -> void:
	var kept: Array[String] = []
	for sid: String in _nux_draining_order:
		if not _nux_draining_sessions.has(sid):
			continue
		var entry: Dictionary = _nux_draining_sessions[sid]
		if now_ticks_ms >= int(entry["expires_ticks_ms"]):
			_nux_draining_sessions.erase(sid)
		else:
			kept.append(sid)
	_nux_draining_order = kept
	while _nux_draining_order.size() > MAX_NUX_DRAINING_SESSIONS:
		var evicted: String = _nux_draining_order.pop_front()
		_nux_draining_sessions.erase(evicted)

func _box_has_extern_handlers(handlers_box: Dictionary) -> bool:
	if handlers_box["updating"]:
		return true
	for snap: Dictionary in handlers_box["generations"].values():
		if not snap["send_handlers"].is_empty() or not snap["source_handlers"].is_empty():
			return true
	return false

func _prune_nux_generations(handlers_box: Dictionary, now_ticks_ms: int) -> void:
	var current_gen: int = int(handlers_box["current_generation"])
	var gens: Dictionary = handlers_box["generations"]
	var retired: Dictionary = handlers_box["generation_retired_at"]
	var old_gens: Array[int] = []
	for gen_key in gens.keys():
		var gen := int(gen_key)
		if gen == current_gen:
			continue
		if retired.has(gen) and now_ticks_ms >= int(retired[gen]):
			gens.erase(gen)
			retired.erase(gen)
		else:
			old_gens.append(gen)
	if old_gens.size() > MAX_NUX_RETAINED_GENERATIONS:
		old_gens.sort()
		var to_drop := old_gens.size() - MAX_NUX_RETAINED_GENERATIONS
		for i in range(to_drop):
			var drop_gen := old_gens[i]
			gens.erase(drop_gen)
			retired.erase(drop_gen)

func _resolve_nux_handler_snapshot(handlers_box: Dictionary, payload: Dictionary) -> Dictionary:
	_prune_nux_generations(handlers_box, Time.get_ticks_msec())
	var raw_gen: Variant = payload.get("handlerGeneration", null)
	if raw_gen != null:
		if raw_gen is int or raw_gen is float:
			var gen := int(raw_gen)
			if handlers_box["generations"].has(gen):
				return handlers_box["generations"][gen]
			if handlers_box["pending_generations"].has(gen):
				return handlers_box["pending_generations"][gen]
		# Do not fall back to a different generation when native stamped a specific one.
		return {}
	return handlers_box["generations"].get(handlers_box["current_generation"], {})

func _retain_nux_draining(session_id: String, handlers_box: Dictionary) -> void:
	if not _box_has_extern_handlers(handlers_box):
		return
	var now_ticks := Time.get_ticks_msec()
	_prune_nux_draining(now_ticks)
	_nux_draining_order.erase(session_id)
	_nux_draining_sessions[session_id] = {
		"box": handlers_box,
		"expires_ticks_ms": now_ticks + NUX_DRAINING_TTL_MS,
	}
	_nux_draining_order.append(session_id)
	_prune_nux_draining(now_ticks)

func _is_nux_expired(payload: Dictionary) -> bool:
	if not payload.has("expiresAtMs") or payload["expiresAtMs"] == null:
		return false
	var expires_at_ms := float(payload["expiresAtMs"])
	return Time.get_unix_time_from_system() * 1000.0 >= expires_at_ms

func _is_nux_lifecycle_active(expected_epoch: int, was_in_tree: bool) -> bool:
	if _nux_detaching or expected_epoch != _nux_lifecycle_epoch:
		return false
	if was_in_tree and not is_inside_tree():
		return false
	return is_available()

func _handle_nux_outcome(payload: Dictionary) -> void:
	var session_id := str(payload.get("sessionId", ""))
	if not _nux_sessions.has(session_id):
		return
	var reg: Dictionary = _nux_sessions[session_id]
	_nux_sessions.erase(session_id)
	_retain_nux_draining(session_id, reg["box"])
	var kind := str(payload.get("kind", ""))
	var outcome: NuxOutcome
	if kind == "exited":
		outcome = NuxOutcome.exited()
	elif kind == "dismissed":
		outcome = NuxOutcome.dismissed(str(payload.get("reason", "")))
	else:
		outcome = NuxOutcome.failed(str(payload.get("errorCode", "error")), str(payload.get("errorMessage", "Standalone Nux execution failed")))
	var handle: NuxPresentationHandle = reg.get("handle")
	if handle != null:
		handle.outcome = outcome
	var callback: Callable = reg.get("on_outcome", Callable())
	if callback.is_valid():
		callback.call(outcome)
	if handle != null:
		handle._emit_finished(outcome)

func _handle_nux_extern_call(payload: Dictionary) -> void:
	var lifecycle_epoch := _nux_lifecycle_epoch
	var was_in_tree := is_inside_tree()
	var request_id := str(payload.get("requestId", ""))
	var session_id := str(payload.get("sessionId", ""))
	var kind := str(payload.get("kind", "send"))
	var library := str(payload.get("library", "")) if payload.get("library") != null else ""
	var extern_name := str(payload.get("name", ""))
	var awaited := bool(payload.get("awaited", kind == "source"))
	if awaited and _is_nux_expired(payload):
		return

	var is_fire_and_forget_send := (not awaited) and kind == "send"
	var has_stamped_generation := payload.get("handlerGeneration", null) != null
	_prune_nux_draining(Time.get_ticks_msec())
	var box: Dictionary = {}
	if _nux_sessions.has(session_id):
		box = _nux_sessions[session_id]["box"]
	elif is_fire_and_forget_send and _nux_draining_sessions.has(session_id):
		box = _nux_draining_sessions[session_id]["box"]

	if not box.is_empty() and not has_stamped_generation:
		while box["updating"]:
			var gate := Waiter.new()
			box["update_waiters"].append(gate)
			await gate.wait()

	if not _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
		return
	if awaited and _is_nux_expired(payload):
		return

	var active_box: Dictionary = {}
	if _nux_sessions.has(session_id):
		active_box = _nux_sessions[session_id]["box"]
	elif is_fire_and_forget_send:
		_prune_nux_draining(Time.get_ticks_msec())
		if _nux_draining_sessions.has(session_id):
			active_box = _nux_draining_sessions[session_id]["box"]

	var snapshot: Dictionary = _resolve_nux_handler_snapshot(active_box, payload) if not active_box.is_empty() else {}
	var result: NuxCallResult
	if snapshot.is_empty():
		if not active_box.is_empty() and has_stamped_generation:
			result = NuxCallResult.failure("stale_handler_generation", "Standalone Nux handler generation is no longer registered", NuxCallResult.FailureCode.REFUSED)
		else:
			result = NuxCallResult.failure("session_closed", "Standalone Nux session is no longer active", NuxCallResult.FailureCode.REFUSED)
	else:
		var key := NuxExternKey.new(extern_name, library)
		var lookup := key.lookup_key()
		var entry: Variant = null
		if awaited or kind == "source":
			entry = snapshot["source_handlers"].get(lookup, snapshot["send_handlers"].get(lookup))
		else:
			entry = snapshot["send_handlers"].get(lookup, snapshot["source_handlers"].get(lookup))
		if entry == null:
			result = NuxCallResult.failure("unhandled_extern", "No Godot handler registered for " + key.display_name(), NuxCallResult.FailureCode.REFUSED)
		else:
			var handler: Callable = entry["handler"]
			if not handler.is_valid():
				result = NuxCallResult.failure("handler_freed", "Godot extern handler target is no longer valid for " + key.display_name(), NuxCallResult.FailureCode.REFUSED)
			else:
				var call_obj := NuxExternCall.new(extern_name, awaited, NuxValue.decode_map(payload.get("arguments")), library)
				var raw: Variant = await handler.call(call_obj)
				if raw is NuxCallResult:
					result = raw
				elif raw == null:
					result = NuxCallResult.ok()
				else:
					var raw_err := NuxValue.validate_variant(raw)
					if raw_err != null:
						result = NuxCallResult.failure("invalid_value", raw_err.message, NuxCallResult.FailureCode.SHAPE)
					else:
						result = NuxCallResult.ok(raw)
	var result_err := result._validate()
	if result_err != null:
		result = NuxCallResult.failure("invalid_value", result_err.message, NuxCallResult.FailureCode.SHAPE)
	if awaited and _is_nux_expired(payload):
		return
	if _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
		await _request_standalone("completeNuxExternCall", {"requestId": request_id, "resultJson": _stringify_nux_json(result._to_wire())})

func _handle_nux_store_request(payload: Dictionary) -> void:
	var lifecycle_epoch := _nux_lifecycle_epoch
	var was_in_tree := is_inside_tree()
	var request_id := str(payload.get("requestId", ""))
	var session_id := str(payload.get("sessionId", ""))
	var operation := str(payload.get("operation", ""))
	var product_id := str(payload.get("productId", ""))
	if _is_nux_expired(payload):
		return
	if not _nux_sessions.has(session_id):
		return
	var box: Dictionary = _nux_sessions[session_id]["box"]
	var has_stamped_generation := payload.get("handlerGeneration", null) != null
	if not has_stamped_generation:
		while box["updating"]:
			var gate := Waiter.new()
			box["update_waiters"].append(gate)
			await gate.wait()
	if not _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
		return
	if _is_nux_expired(payload) or not _nux_sessions.has(session_id):
		return

	var snapshot: Dictionary = _resolve_nux_handler_snapshot(_nux_sessions[session_id]["box"], payload)
	var delegate: NuxStoreDelegate = null
	if not snapshot.is_empty() and snapshot["store_mode"] == NuxStoreConfig.Mode.CUSTOM:
		delegate = snapshot["store_delegate"]

	if operation == "product":
		var resp := {"found": false}
		if delegate == null:
			resp = {"found": false, "errorCode": "other", "errorMessage": "No custom NuxStoreDelegate is registered"}
		else:
			var raw: Variant = await delegate.product(product_id)
			if raw is NuxStoreProduct:
				resp = {"found": true, "product": raw._to_wire()}
			elif raw is Dictionary and raw.has("errorCode"):
				resp = {"found": false, "errorCode": str(raw.get("errorCode", "other")), "errorMessage": str(raw.get("errorMessage", "Store lookup failed"))}
		if not _is_nux_expired(payload) and _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
			await _request_standalone("completeNuxStoreProduct", {"requestId": request_id, "responseJson": _stringify_nux_json(resp)})
		return

	if operation == "has":
		var resp := {"owned": false}
		if delegate == null:
			resp = {"owned": false, "errorCode": "other", "errorMessage": "No custom NuxStoreDelegate is registered"}
		else:
			var raw: Variant = await delegate.has(product_id)
			if raw is bool:
				resp = {"owned": raw}
			elif raw is Dictionary and raw.has("errorCode"):
				resp = {"owned": false, "errorCode": str(raw.get("errorCode", "other")), "errorMessage": str(raw.get("errorMessage", "Store lookup failed"))}
		if not _is_nux_expired(payload) and _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
			await _request_standalone("completeNuxStoreHas", {"requestId": request_id, "responseJson": _stringify_nux_json(resp)})
		return

	if operation == "purchase" or operation == "restore":
		var status := NuxStoreDelegate.PurchaseStatus.FAILED
		if delegate != null:
			if operation == "purchase":
				status = await delegate.purchase(product_id)
			else:
				status = await delegate.restore()
		var status_wire: String = ["completed", "canceled", "failed", "pending"][status]
		if not _is_nux_expired(payload) and _is_nux_lifecycle_active(lifecycle_epoch, was_in_tree):
			await _request_standalone("completeNuxStoreStatus", {"requestId": request_id, "status": status_wire})

func _validate_value_map(values: Dictionary) -> NuxieError:
	var key_err := NuxValue._validate_dictionary_keys(values)
	if key_err != null:
		return key_err
	for key in values.keys():
		var err := NuxValue.validate_variant(values[key])
		if err != null:
			return err
	return null

func _normalize_extern_handlers(raw: Dictionary) -> Dictionary:
	var out := {}
	for k in raw.keys():
		var handler: Variant = raw[k]
		if not handler is Callable:
			continue
		var key_obj: NuxExternKey = NuxExternKey.new(k.name, k.library) if k is NuxExternKey else NuxExternKey.new(str(k))
		if key_obj.name.is_empty():
			continue
		out[key_obj.lookup_key()] = {"key": key_obj, "handler": handler}
	return out

func _encode_extern_keys(normalized: Dictionary) -> Array:
	var out: Array = []
	for entry: Dictionary in normalized.values():
		out.append(entry["key"]._to_wire())
	return out
