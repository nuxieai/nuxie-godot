extends SceneTree

const ExportPlugin = preload("res://addons/nuxie/android/export_plugin.gd")
const Client = preload("res://addons/nuxie/nuxie.gd")
const Wire = preload("res://addons/nuxie/internal/wire.gd")
const Waiter = preload("res://addons/nuxie/internal/waiter.gd")
const EditorIntegration = preload("res://addons/nuxie/editor-plugin.gd")
var failures := 0
var checks := 0

class Bridge extends RefCounted:
	var messages: Array[String] = []
	var requests: Array[Dictionary] = []
	var session := ""
	var customer := "anonymous"
	var generation := "1"
	var hold := ""
	var malformed := false
	var bad_snapshot := false
	var shutdown_error := ""
	var nux_update_handlers_error := ""
	var java_checks := 0
	func has_java_method(method: String) -> bool:
		java_checks += 1
		return method in ["dispatch", "pop_message"]
	func snapshot(revision: String = "1") -> Dictionary:
		return {"identityGeneration": generation, "revision": revision, "state": "ready", "all": {"premium": {"featureId": "premium", "allowed": true, "isMetered": false, "balance": null, "unlimited": false, "endsAtMs": null, "staleAtMs": null}}}
	func event(name: String, payload: Dictionary, attached: String = "") -> void:
		messages.append(JSON.stringify({"session": session if attached.is_empty() else attached, "name": name, "payload": payload}))
	func standalone_event(name: String, payload: Dictionary) -> void:
		messages.append(JSON.stringify({"standalone": true, "name": name, "payload": payload}))
	func dispatch(raw: String) -> void:
		var request: Dictionary = JSON.parse_string(raw)
		requests.append(request)
		var args: Dictionary = request.arguments
		var result: Variant = null
		if hold == request.method:
			return
		match request.method:
			"configure":
				var config: Dictionary = JSON.parse_string(args.configuration)
				session = config.session
				result = {"contract": 1, "session": session, "snapshot": null if bad_snapshot else snapshot()}
			"shutdown":
				if not shutdown_error.is_empty():
					messages.append(JSON.stringify({"requestId": request.requestId, "error": {"code": shutdown_error, "message": "Native setup is still owned"}}))
					return
				if not session.is_empty() and args.session != session:
					messages.append(JSON.stringify({"requestId": request.requestId, "error": {"code": "sessionExpired", "message": "Session already detached"}}))
					return
				session = ""
			"getIdentity":
				result = {"distinctId": customer, "anonymousId": "anonymous", "isIdentified": customer != "anonymous"}
			"identify", "reset":
				customer = args.get("customerId", "rotated-anonymous")
				generation = str(int(generation) + 1)
				event("features", snapshot("3"))
				result = snapshot("2")
			"hasFeature":
				result = {"featureId": args.featureId, "allowed": false, "isMetered": true, "balance": 0, "unlimited": false, "endsAtMs": null, "staleAtMs": null}
			"spendFeature":
				var command: Dictionary = JSON.parse_string(args.options)
				result = {"featureId": args.featureId, "operation": command.operation, "amount": command.amount, "spent": true, "reason": null, "balance": 0, "unlimited": false}
			"refreshFeatures":
				result = {"all": snapshot().all}
			"navigate":
				result = {"handled": true}
			"canHandleWebClaimUrl":
				result = {"canHandle": str(args.get("url", "")).contains("/r/")}
			"handleDeepLink":
				if str(args.get("url", "")).contains("/r/"):
					result = {"result": {"status": "redeemed", "outcome": "folded_web_person", "kind": "web_claim", "isWebSessionReturn": false, "personId": "p1", "verifiedEmail": "alice@example.com", "stripeCustomerId": "cus_1", "entitlements": {"pro": true}, "features": {"pro": {"active": true, "unlimited": true, "balance": null, "endsAtMs": 1800000000000}}, "customerProperties": {"goal": "focus", "tags": ["a", "b"], "meta": {"tier": 2}}, "webContext": {"experienceId": "exp_1", "productId": "prod_1", "returnScreen": "welcome", "quizAnswers": {"goal": "focus", "streak": 7}, "attribution": {"utm_source": "meta"}, "values": {"plan": "yearly"}}, "authoredExperienceId": null, "returnRoute": null, "returnParams": null, "returnMode": null, "persistedState": null, "sessionId": null, "cancelled": false}}
				else:
					result = {"result": null}
			"handleIntent":
				result = {"result": null}
			"redeemWebClaimUrl":
				if not str(args.get("url", "")).contains("/r/"):
					messages.append(JSON.stringify({"requestId": request.requestId, "error": {"code": "invalid_url", "message": "URL does not carry a valid web claim token.", "isWebFunnelError": true, "isRetryable": false}}))
					return
				result = {"status": "redeemed", "outcome": "same_person", "kind": "web_session_return", "isWebSessionReturn": true, "personId": "p1", "verifiedEmail": null, "stripeCustomerId": null, "entitlements": {"pro": true}, "features": {}, "customerProperties": {"plan": "annual"}, "webContext": null, "authoredExperienceId": "auth_paywall", "returnRoute": "post_checkout", "returnParams": {"plan": "annual"}, "returnMode": "push", "persistedState": {"step": 3, "answers": ["pro"], "cleared": null}, "sessionId": "wss_1", "cancelled": false}
			"redeemWebClaimToken":
				if str(args.get("token", "")) == "tok_expired":
					messages.append(JSON.stringify({"requestId": request.requestId, "error": {"code": "claim_expired", "message": "Claim expired", "isWebFunnelError": true, "statusCode": 410, "manageUrl": "https://demo.nuxie.app/manage", "retryAfterMs": 2500, "isRetryable": false}}))
					return
				result = {"status": "redeemed", "outcome": "same_person", "kind": "web_session_return", "isWebSessionReturn": true, "personId": "p1", "verifiedEmail": null, "stripeCustomerId": null, "entitlements": {"pro": true}, "features": {}, "customerProperties": {}, "webContext": null, "authoredExperienceId": "auth_paywall", "returnRoute": "fallback", "returnParams": {"source": "cancel"}, "returnMode": "replace", "persistedState": {"abandoned": true}, "sessionId": "wss_1", "cancelled": true}
			"prepareWebSession":
				result = {"sessionId": "wss_1", "sessionUrl": "https://demo.nuxie.app/s/wss_1", "expiresAtMs": 1800000600000, "precreatedStripeSessionId": "cs_test_1"}
			"openWebSession":
				if args.has("webSession"):
					result = JSON.parse_string(args.webSession)
				else:
					result = {"sessionId": "wss_2", "sessionUrl": "https://demo.nuxie.app/s/wss_2", "expiresAtMs": 1800000900000, "precreatedStripeSessionId": null}
			"getWebSessionStatus":
				var returned_id: String = "wss_other" if str(args.sessionId) == "wss_mismatch" else str(args.sessionId)
				result = {"sessionId": returned_id, "status": "completed", "authoredExperienceId": "auth_paywall", "targetRoute": "checkout", "returnRoute": "thanks", "returnParams": {"tier": "pro"}, "returnMode": "go", "persistedState": {"step": 4, "nested": {"done": true}}, "claimToken": "tok_reconcile", "completedAtMs": 1800000300000, "expiresAtMs": 1800000600000}
			"reconcilePendingWebSession":
				result = null
			"nuxUpdateHandlers":
				if not nux_update_handlers_error.is_empty():
					messages.append(JSON.stringify({"requestId": request.requestId, "error": {"code": nux_update_handlers_error, "message": "Unsupported modal update"}}))
					return
		messages.append(JSON.stringify({"requestId": request.requestId} if malformed else {"requestId": request.requestId, "result": JSON.stringify(result) if result is Dictionary else result}))
	func pop_message() -> String:
		return messages.pop_front() if not messages.is_empty() else ""

class Controller extends NuxiePurchaseController:
	var count := 0
	func purchase(_product: NuxieStoreProduct) -> NuxiePurchaseResult:
		count += 1
		return NuxiePurchaseResult.cancelled()

class FakeNuxStore extends NuxStoreDelegate:
	var calls: Array[String] = []
	func product(product_id: String) -> Variant:
		calls.append("product:" + product_id)
		if product_id == "pro_annual":
			return NuxStoreProduct.new("pro_annual", "Pro Annual", "$49.99", "year", "$4.17", false, NuxStoreOffer.new(NuxStoreOffer.Kind.FREE_TRIAL, "", "week", 1, 1, true))
		return {"errorCode": "offline", "errorMessage": "No network"}
	func has(product_id: String) -> Variant:
		calls.append("has:" + product_id)
		return product_id == "pro_annual"
	func purchase(product_id: String) -> PurchaseStatus:
		calls.append("purchase:" + product_id)
		return PurchaseStatus.COMPLETED
	func restore() -> PurchaseStatus:
		calls.append("restore")
		return PurchaseStatus.PENDING

class FallbackNuxStore extends NuxStoreDelegate:
	func product(product_id: String) -> Variant:
		if product_id == "owned_pro":
			return NuxStoreProduct.new("owned_pro", "Owned Pro", "$9.99", "month", "", true)
		return {"errorCode": "offline", "errorMessage": "Store offline"}

func check(value: bool, message: String) -> void:
	checks += 1
	if not value:
		failures += 1
		push_error(message)

func _capture(output: Array, operation: Callable) -> void:
	output.append(await operation.call())

func _initialize() -> void:
	create_timer(15.0).timeout.connect(func() -> void:
		push_error("Godot client-test timed out after 15s (checks=%d, failures=%d)" % [checks, failures])
		quit(1))
	_run.call_deferred()

func _write_text(path: String, text: String) -> bool:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		check(false, "Unable to write %s (error %d)" % [path, FileAccess.get_open_error()])
		quit(1)
		return false
	file.store_string(text)
	file.close()
	return true

func _run() -> void:
	var descriptor := "user://nuxie-descriptor-test.gdip"
	var marker := descriptor + ".sha256"
	for changed in [false, true]:
		if not _write_text(descriptor, "managed descriptor"):
			return
		if not _write_text(marker, FileAccess.get_sha256(descriptor)):
			return
		if changed and not _write_text(descriptor, "user modification"):
			return
		EditorIntegration._remove_ios_descriptor(descriptor)
		check(FileAccess.file_exists(descriptor) == changed and FileAccess.file_exists(marker) == changed, "Disable removes only the unchanged managed descriptor and marker")
	DirAccess.remove_absolute(marker)
	EditorIntegration._remove_ios_descriptor(descriptor)
	check(FileAccess.get_file_as_string(descriptor) == "user modification", "Disable preserves a descriptor without an ownership marker")
	DirAccess.remove_absolute(descriptor)
	if not _write_text(marker, "previous checksum"):
		return
	EditorIntegration._remove_ios_descriptor(descriptor)
	check(not FileAccess.file_exists(marker), "Disable removes an orphan ownership marker")
	for pair in [
		["/Users/Game Projects/a#b", "file:///Users/Game%20Projects/a%23b"],
		["C:/Game Projects/a#b", "file:///C:/Game%20Projects/a%23b"],
		["C:\\Game Projects\\maven", "file:///C:/Game%20Projects/maven"],
		["//server/share/Game Projects/maven", "file://server/share/Game%20Projects/maven"],
	]:
		check(ExportPlugin._maven_repository_uri(pair[0]) == pair[1], "Portable Maven file URI: " + pair[0])
	check(ExportPlugin._expected_godot_version({"schemaVersion": 2, "host": {"godot": "4.7.2"}}) == "4.7.2", "ExportPlugin reads v2 host.godot pin")
	check(ExportPlugin._expected_godot_version({"godot": "4.7.2"}) == "4.7.2", "ExportPlugin falls back to legacy v1 godot pin")
	check(ExportPlugin._expected_godot_version({}) == "missing", "ExportPlugin reports missing godot pin cleanly")
	var client := Client.new()
	root.add_child(client)
	var pre_diag := client.diagnose()
	check(pre_diag.sdk_version == "0.12.0" and pre_diag.status == "unconfigured" and not pre_diag.configured and pre_diag.distinct_id == "" and pre_diag.feature_count == 0 and not str(pre_diag.platform).is_empty() and pre_diag.hints.size() >= 2, "diagnose() reports unconfigured unavailable desktop state with actionable hints")
	var unsupported := await client.configure(NuxieOptions.new())
	check(not unsupported.ok, "Desktop must not silently simulate native success")
	Nux._set_client_for_tests(client)
	check(not (await Nux.preload_bundle(NuxSource.app_bundle("welcome"))).ok, "Standalone Nux fails cleanly without native plugin")
	var bridge := Bridge.new()
	client._bridge = bridge
	client._platform_override = "iOS"
	var attached_diag := client.diagnose()
	check(attached_diag.platform == "iOS" and attached_diag.status == "unconfigured" and not attached_diag.configured and attached_diag.hints.size() == 1, "diagnose() drops unavailable hint once native bridge is attached")

	# Zero-cloud standalone Nux tests (BEFORE cloud client.configure!)
	var tagged := NuxValue.record({
		"none": NuxValue.null_value(),
		"flag": NuxValue.bool_value(true),
		"count": NuxValue.number(42.5),
		"title": NuxValue.string("Standalone"),
		"timeout": NuxValue.duration_ms(15000),
		"at": NuxValue.moment_ms(9007199254740993),
		"items": NuxValue.list([NuxValue.number(1), NuxValue.duration_ms(500)]),
	}).to_tagged()
	var decoded := NuxValue.from_tagged(JSON.parse_string(JSON.stringify(tagged)))
	check(decoded.kind == NuxValue.Kind.RECORD and decoded.record_val["timeout"].kind == NuxValue.Kind.DURATION_MS and decoded.record_val["timeout"].milliseconds_val == 15000, "NuxValue round-trips duration_ms through JSON losslessly")
	check(decoded.record_val["at"].kind == NuxValue.Kind.MOMENT_MS and decoded.record_val["at"].milliseconds_val == 9007199254740993, "NuxValue round-trips 64-bit moment_ms through JSON losslessly")
	check(NuxValue.number(INF)._validate() != null, "NuxValue rejects non-finite numbers")
	check(NuxCallResult.ok(Vector2.ZERO)._validate() != null and NuxCallResult.fields([Vector2.ZERO])._validate() != null, "NuxCallResult rejects unsupported variant values")
	check(NuxTrustPolicy.signed([NuxPublicKey.new("nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")], "com.example.app", 2.9)._validate() != null, "Signed policy rejects fractional minimum_version")
	check(NuxTrustPolicy.signed([NuxPublicKey.new("nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")], "com.example.app", true)._validate() != null, "Signed policy rejects boolean minimum_version")
	check(NuxTrustPolicy.signed([NuxPublicKey.new("nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")], "com.example.app", 0)._validate().code == "invalidTrustPolicy", "Signed policy rejects zero minimum_version")
	check(NuxTrustPolicy.signed([NuxPublicKey.new("nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")], "   ")._validate().code == "invalidTrustPolicy", "Signed policy rejects blank bundle_id")
	check(NuxTrustPolicy.signed([NuxPublicKey.new("nuxpub1:11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=")], "com.example.app", null, true, -1)._validate().code == "invalidTrustPolicy", "Signed policy rejects negative clock_skew_tolerance_ms")
	var neg_temporal_wire := NuxValue.duration_ms(-9007199254740993).to_tagged()
	check(neg_temporal_wire["v"] is String and neg_temporal_wire["v"] == "-9007199254740993", "64-bit negative duration_ms encodes as lossless decimal string")
	check(NuxValue.from_tagged(JSON.parse_string(JSON.stringify(neg_temporal_wire))).milliseconds_val == -9007199254740993, "64-bit negative duration_ms round-trips losslessly")
	check(NuxValue.from_tagged({"t": "moment_ms", "v": 1735689600000}).milliseconds_val == 1735689600000, "Numeric moment_ms wire vector decodes accurately")
	check(NuxValue.from_tagged({"t": "string", "v": "Hello Nuxie 🌍"}).string_val == "Hello Nuxie 🌍", "Unicode string wire vector decodes accurately")
	var deep_val := NuxValue.null_value()
	for _depth_i in range(65):
		deep_val = NuxValue.list([deep_val])
	var deep_err := deep_val._validate()
	check(deep_err != null and deep_err.code == "invalidValue", "NuxValue nesting depth > 64 fails validation with invalidValue")
	var user_dir_wire := NuxSource.directory("user://welcome.nux")._to_wire()
	check(not str(user_dir_wire["path"]).begins_with("user://"), "NuxSource resolves user:// paths before native serialization")
	var fallback_store := FallbackNuxStore.new()
	check((await fallback_store.has("owned_pro")) == true, "Default NuxStoreDelegate.has falls back to product().owned")
	var fallback_err: Variant = await fallback_store.has("offline_sku")
	check(fallback_err is Dictionary and fallback_err.get("errorCode") == "offline", "Default NuxStoreDelegate.has propagates product() store errors")

	var invalid_signed := NuxSource.remote("https://cdn.example.com/welcome.nux", NuxTrustPolicy.signed([], "com.example.welcome"))
	check(not (await Nux.preload_bundle(invalid_signed)).ok, "Signed policy rejects empty key list")
	var bad_bundle_trust := NuxSource.app_bundle("welcome")
	bad_bundle_trust.trust = NuxTrustPolicy.development()
	var bad_bundle_res := await Nux.preload_bundle(bad_bundle_trust)
	check(not bad_bundle_res.ok and bad_bundle_res.error.code == "invalidTrustPolicy", "AppBundle rejects non-app_bundle trust policy")
	var inline_cfg := NuxConfiguration.new()
	inline_cfg.presentation_mode = NuxConfiguration.PresentationMode.INLINE_ONLY
	var inline_res := await Nux.present(NuxSource.app_bundle("welcome"), inline_cfg)
	check(not inline_res.ok and inline_res.error.code == "unsupportedOperation", "INLINE_ONLY rejected on Godot modal present")
	var signed_policy := NuxTrustPolicy.signed(
		[NuxPublicKey.new("nux-pk-1:key1", "release-2026")],
		"com.example.welcome",
		3,
		false,
		60000,
		true,
		"/tmp/wm.json",
		"com.example.cdn"
	)
	var remote_source := NuxSource.remote("https://cdn.example.com/welcome.nux", signed_policy, NuxSource.CachePolicy.NETWORK_FIRST_WITH_FALLBACK)
	check((await Nux.preload_bundle(remote_source)).ok, "Zero-cloud standalone preload succeeds without cloud configure")
	var preload_payload: Dictionary = JSON.parse_string(bridge.requests[-1].arguments.sourceJson)
	check(preload_payload.kind == "remote" and preload_payload.cachePolicy == "network_first_with_fallback" and preload_payload.trust.kind == "signed" and preload_payload.trust.bundleId == "com.example.welcome" and preload_payload.trust.enforceMonotonicVersion == true, "Remote signed NuxSource wire format matches")

	var fake_store := FakeNuxStore.new()
	var extern_calls: Array = []
	var callback_outcomes: Array = []
	var nux_cfg := NuxConfiguration.new()
	nux_cfg.resources = {"userName": NuxValue.string("Levi"), "cooldown": NuxValue.duration_ms(3000)}
	nux_cfg.start_event = "launch"
	nux_cfg.presentation_mode = NuxConfiguration.PresentationMode.NATIVE_MODALS
	nux_cfg.color_scheme = NuxConfiguration.ColorSchemeMode.DARK
	nux_cfg.store = NuxStoreConfig.custom(fake_store)
	nux_cfg.add_send_handler(NuxExternKey.new("track", "analytics"), func(call: NuxExternCall) -> NuxCallResult:
		extern_calls.append(call)
		return NuxCallResult.ok(NuxValue.string("recorded")))
	nux_cfg.add_source_handler(NuxExternKey.new("profile"), func(_call: NuxExternCall) -> NuxCallResult:
		return NuxCallResult.fields([NuxValue.string("Levi"), NuxValue.bool_value(true)]))
	nux_cfg.on_outcome = func(o: NuxOutcome) -> void: callback_outcomes.append(o)

	var presented := await Nux.present(NuxSource.app_bundle("welcome"), nux_cfg)
	check(presented.ok and presented.handle != null, "Zero-cloud standalone present succeeds without cloud configure")
	var handle := presented.handle
	check((await handle.set_resource("points", NuxValue.number(99))).ok, "Reactive set_resource dispatches")
	check((await handle.set_color_scheme(NuxConfiguration.ColorSchemeMode.LIGHT)).ok, "Reactive set_color_scheme dispatches")

	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-1",
		"sessionId": handle.session_id,
		"kind": "send",
		"library": "analytics",
		"name": "track",
		"awaited": false,
		"arguments": {"screen": NuxValue.string("hero").to_tagged()},
	})
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-2",
		"sessionId": handle.session_id,
		"kind": "source",
		"name": "profile",
		"awaited": true,
		"arguments": {},
	})
	bridge.standalone_event("nuxStoreRequest", {"requestId": "st-1", "sessionId": handle.session_id, "operation": "product", "productId": "pro_annual"})
	bridge.standalone_event("nuxStoreRequest", {"requestId": "st-2", "sessionId": handle.session_id, "operation": "has", "productId": "pro_annual"})
	bridge.standalone_event("nuxStoreRequest", {"requestId": "st-3", "sessionId": handle.session_id, "operation": "purchase", "productId": "pro_annual"})
	bridge.standalone_event("nuxStoreRequest", {"requestId": "st-4", "sessionId": handle.session_id, "operation": "restore"})
	await process_frame
	await process_frame
	check(extern_calls.size() == 1 and extern_calls[0].library == "analytics" and extern_calls[0].arguments["screen"].string_val == "hero", "Library-qualified extern handler dispatched")
	check(bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall").size() == 2, "Extern replies sent to native")
	check(fake_store.calls == ["product:pro_annual", "has:pro_annual", "purchase:pro_annual", "restore"], "Custom NuxStoreDelegate handled all 4 operations")

	bridge.nux_update_handlers_error = "unsupportedOperation"
	var rejected_update := await handle.update_handlers({NuxExternKey.new("v2"): func(_c: NuxExternCall) -> NuxCallResult: return NuxCallResult.ok()})
	check(not rejected_update.ok and rejected_update.error.code == "unsupportedOperation", "Failed update_handlers surfaces native error")
	bridge.nux_update_handlers_error = ""
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-keep",
		"sessionId": handle.session_id,
		"kind": "send",
		"library": "analytics",
		"name": "track",
		"awaited": false,
		"arguments": {"screen": NuxValue.string("preserved").to_tagged()},
	})
	await process_frame
	await process_frame
	check(extern_calls.size() == 2 and extern_calls[1].arguments["screen"].string_val == "preserved", "Failed update_handlers preserves existing GDScript registrations")
	check((await handle.update_handlers({NuxExternKey.new("v2"): func(_c: NuxExternCall) -> NuxCallResult: return NuxCallResult.ok(), NuxExternKey.new("bad_shape"): func(_c: NuxExternCall) -> NuxCallResult: return NuxCallResult.ok(NuxValue.number(NAN))})).ok, "Live update_handlers dispatches")
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-bad-shape",
		"sessionId": handle.session_id,
		"kind": "source",
		"name": "bad_shape",
		"awaited": true,
		"expiresAtMs": Time.get_unix_time_from_system() * 1000.0 + 30000.0,
		"arguments": {},
	})
	bridge.standalone_event("nuxStoreRequest", {
		"requestId": "st-expired",
		"sessionId": handle.session_id,
		"operation": "purchase",
		"productId": "pro_annual",
		"expiresAtMs": Time.get_unix_time_from_system() * 1000.0 - 1000.0,
	})
	await process_frame
	await process_frame
	var bad_shape_replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-bad-shape")
	check(bad_shape_replies.size() == 1 and JSON.parse_string(bad_shape_replies[0].arguments.resultJson).get("code") == "shape", "Invalid NuxValue result settles with shape failure")
	check(fake_store.calls.size() == 4, "Expired nuxStoreRequest does not invoke delegate")

	check((await handle.dismiss("user_closed")).ok, "Dismiss dispatches")
	bridge.standalone_event("nuxOutcome", {"sessionId": handle.session_id, "kind": "dismissed", "reason": "user_closed"})
	var terminal := await handle.wait_for_outcome()
	check(terminal.kind == NuxOutcome.Kind.DISMISSED and terminal.reason == "user_closed" and callback_outcomes.size() == 1, "Standalone outcome settles waiter and callback")

	# Late fire-and-forget send after outcome runs via draining session while late source gets session_closed.
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-late-send",
		"sessionId": handle.session_id,
		"kind": "send",
		"name": "v2",
		"awaited": false,
		"arguments": {},
	})
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-late-source",
		"sessionId": handle.session_id,
		"kind": "source",
		"name": "v2",
		"awaited": true,
		"arguments": {},
	})
	await process_frame
	await process_frame
	var late_send_replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-late-send")
	var late_source_replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-late-source")
	check(late_send_replies.size() == 1 and JSON.parse_string(late_send_replies[0].arguments.resultJson).get("kind") == "ok", "Late fire-and-forget send runs via draining session")
	check(late_source_replies.size() == 1 and JSON.parse_string(late_source_replies[0].arguments.resultJson).get("reason") == "session_closed", "Late awaited source after outcome returns session_closed")
	check(not handle._update_handlers_fn.is_valid(), "Presentation handle releases closures on terminal outcome")
	check(str(bridge.requests[0].requestId).split(":").size() == 3, "Standalone request IDs include per-client token")

	# Cloud shutdown must not cancel in-flight standalone requests, and _exit_tree dispatches nuxDetach for in-flight nuxPresent.
	var detached_client := Client.new()
	root.add_child(detached_client)
	var detached_bridge := Bridge.new()
	detached_client._bridge = detached_bridge
	detached_client._platform_override = "iOS"
	detached_bridge.hold = "nuxPresent"
	var pending_present_out: Array = []
	_capture(pending_present_out, func(): return await detached_client.nux_present(NuxSource.app_bundle("welcome")))
	await process_frame
	root.remove_child(detached_client)
	check(detached_bridge.requests.any(func(r: Dictionary) -> bool: return r.method == "nuxDetach"), "_exit_tree dispatches nuxDetach even when nuxPresent is still pending")
	detached_client.free()

	# Freed extern target returns structured refusal rather than runtime error.
	var temp_node := Node.new()
	var freed_cfg := NuxConfiguration.new()
	freed_cfg.add_source_handler(NuxExternKey.new("freed_call"), Callable(temp_node, "get_name"))
	var freed_presented := await Nux.present(NuxSource.app_bundle("welcome"), freed_cfg)
	check(freed_presented.ok and freed_presented.handle != null, "Present with node callable succeeds")
	temp_node.free()
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-freed",
		"sessionId": freed_presented.handle.session_id,
		"kind": "source",
		"name": "freed_call",
		"awaited": true,
		"arguments": {},
	})
	await process_frame
	await process_frame
	var freed_replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-freed")
	check(freed_replies.size() == 1 and JSON.parse_string(freed_replies[0].arguments.resultJson).get("reason") == "handler_freed", "Freed extern handler target returns structured refusal")
	bridge.standalone_event("nuxOutcome", {"sessionId": freed_presented.handle.session_id, "kind": "exited"})
	await process_frame

	# Round 2 regressions: record key validation, full float precision, immutable store snapshot, generation ownership, and post-detach callback guard.
	var non_string_rec := NuxValue.record({1: "bad"})
	check(non_string_rec._validate() != null and non_string_rec._validate().code == "invalidValue", "Non-string record key fails validation")
	var colliding := {}
	colliding[1] = "int_key"
	colliding["1"] = "str_key"
	check(NuxValue.validate_variant(colliding) != null and NuxValue.from_variant(colliding)._validate() != null, "Non-string/colliding dictionary keys fail validation")
	check(NuxValue.validate_variant({NodePath("a"): 1}) != null, "NodePath record key fails validation")
	var tiny_cfg := NuxConfiguration.new()
	tiny_cfg.resources = {"tiny": 1e-40}
	var mutable_store := NuxStoreConfig.custom(fake_store)
	tiny_cfg.store = mutable_store
	var gen_log: Array[String] = []
	tiny_cfg.add_source_handler(NuxExternKey.new("gen_op"), func(_c: NuxExternCall) -> NuxCallResult:
		gen_log.append("gen0")
		return NuxCallResult.ok("g0"))
	var gen_res := await Nux.present(NuxSource.app_bundle("welcome"), tiny_cfg)
	check(gen_res.ok and gen_res.handle != null, "Present with full-precision float and custom store succeeds")
	var present_reqs := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "nuxPresent")
	var last_present_json: String = present_reqs[-1].arguments.startPayloadJson
	var parsed_present: Dictionary = JSON.parse_string(last_present_json)
	check(abs(float(parsed_present.resources.tiny.v) - 1e-40) < 1e-46 and float(parsed_present.resources.tiny.v) > 0.0, "Full-precision tiny float survives JSON serialization")
	mutable_store.mode = NuxStoreConfig.Mode.DISABLED
	mutable_store.delegate = null
	var store_calls_before_snap := fake_store.calls.size()
	bridge.standalone_event("nuxStoreRequest", {
		"requestId": "st-snap",
		"sessionId": gen_res.handle.session_id,
		"operation": "has",
		"productId": "pro_annual",
		"handlerGeneration": 0,
	})
	await process_frame
	await process_frame
	check(fake_store.calls.size() == store_calls_before_snap + 1, "Mutating caller NuxStoreConfig after nux_present does not affect active snapshot")

	bridge.hold = "nuxUpdateHandlers"
	var pending_update_out: Array = []
	_capture(pending_update_out, func(): return await gen_res.handle.update_handlers(
		null,
		{NuxExternKey.new("gen_op"): func(_c: NuxExternCall) -> NuxCallResult:
			gen_log.append("gen1")
			return NuxCallResult.ok("g1")},
	))
	await process_frame
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-gen0-while-updating",
		"sessionId": gen_res.handle.session_id,
		"kind": "source",
		"name": "gen_op",
		"awaited": true,
		"handlerGeneration": 0,
		"arguments": {},
	})
	await process_frame
	await process_frame
	check(gen_log == ["gen0"], "Queued gen-0 native request dispatches immediately to gen-0 while gen-1 update_handlers is pending")
	bridge.hold = ""
	var held_update_req: Dictionary = bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "nuxUpdateHandlers")[-1]
	bridge.messages.append(JSON.stringify({"requestId": held_update_req.requestId, "result": {}}))
	await process_frame
	await process_frame
	check(pending_update_out.size() == 1 and pending_update_out[0].ok, "Held update_handlers settles cleanly")
	bridge.standalone_event("nuxOutcome", {"sessionId": gen_res.handle.session_id, "kind": "exited"})
	await process_frame

	# Async extern callback settling after _exit_tree must NOT dispatch completeNuxExternCall.
	var async_client := Client.new()
	root.add_child(async_client)
	var async_bridge := Bridge.new()
	async_client._bridge = async_bridge
	async_client._platform_override = "iOS"
	var async_gate := Waiter.new()
	var async_cfg := NuxConfiguration.new()
	async_cfg.add_source_handler(NuxExternKey.new("slow_op"), func(_c: NuxExternCall) -> NuxCallResult:
		await async_gate.wait()
		return NuxCallResult.ok("late"))
	var async_presented := await async_client.nux_present(NuxSource.app_bundle("welcome"), async_cfg)
	check(async_presented.ok and async_presented.handle != null, "Async extern detach test session starts")
	async_bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-after-detach",
		"sessionId": async_presented.handle.session_id,
		"kind": "source",
		"name": "slow_op",
		"awaited": true,
		"handlerGeneration": 0,
		"arguments": {},
	})
	await process_frame
	root.remove_child(async_client)
	async_gate.finish({})
	await process_frame
	await process_frame
	var post_detach_replies := async_bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-after-detach")
	check(post_detach_replies.is_empty(), "Async callback settling after _exit_tree does not dispatch completeNuxExternCall")
	async_client.free()

	# Round 3 regressions: unknown stamped generation rejected, extern keys copied, generations bounded, reentrant detach blocked, and present timeout reconciled.
	var r3_key := NuxExternKey.new("abc", "lib1")
	var r3_cfg := NuxConfiguration.new()
	r3_cfg.add_source_handler(r3_key, func(_c: NuxExternCall) -> NuxCallResult: return NuxCallResult.ok("ok"))
	r3_cfg.store = NuxStoreConfig.custom(fake_store)
	var r3_res := await Nux.present(NuxSource.app_bundle("welcome"), r3_cfg)
	check(r3_res.ok and r3_res.handle != null, "Round 3 regression session starts")
	r3_key.name = "mutated_after_present"
	check((await r3_res.handle.update_handlers(null, null, true, null)).ok, "Partial update_handlers succeeds after caller mutates NuxExternKey")
	var last_update_payload: Dictionary = JSON.parse_string(bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "nuxUpdateHandlers")[-1].arguments.handlersJson)
	check(last_update_payload.sourceKeys.size() == 1 and last_update_payload.sourceKeys[0].name == "abc", "Copied NuxExternKey preserves original wire key despite caller mutation")

	var store_calls_before_unknown_gen := fake_store.calls.size()
	bridge.standalone_event("nuxStoreRequest", {
		"requestId": "st-unknown-gen",
		"sessionId": r3_res.handle.session_id,
		"operation": "purchase",
		"productId": "pro_annual",
		"handlerGeneration": 999,
	})
	bridge.standalone_event("nuxExternCall", {
		"requestId": "ext-unknown-gen",
		"sessionId": r3_res.handle.session_id,
		"kind": "source",
		"library": "lib1",
		"name": "abc",
		"awaited": true,
		"handlerGeneration": 999,
		"arguments": {},
	})
	await process_frame
	await process_frame
	check(fake_store.calls.size() == store_calls_before_unknown_gen, "Unknown stamped handlerGeneration does not invoke stale store delegate")
	var unknown_gen_replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completeNuxExternCall" and r.arguments.get("requestId") == "ext-unknown-gen")
	check(unknown_gen_replies.size() == 1 and JSON.parse_string(unknown_gen_replies[0].arguments.resultJson).get("reason") == "stale_handler_generation", "Unknown stamped handlerGeneration returns stale_handler_generation refusal")

	# Repeated update_handlers calls bound retained old generation snapshots.
	for i in range(15):
		check((await r3_res.handle.update_handlers(null, {NuxExternKey.new("abc", "lib1"): func(_c: NuxExternCall) -> NuxCallResult: return NuxCallResult.ok(i)})).ok, "Repeated update_handlers succeeds")
	var retained_gens: Dictionary = client._nux_sessions[r3_res.handle.session_id]["box"]["generations"]
	check(retained_gens.size() <= client.MAX_NUX_RETAINED_GENERATIONS + 1, "Obsolete handler generations are bounded during long-lived sessions")
	bridge.standalone_event("nuxOutcome", {"sessionId": r3_res.handle.session_id, "kind": "exited"})
	await process_frame

	# Reentrant Nux.present from detach outcome listener is rejected before dispatching after nuxDetach.
	var reentrant_client := Client.new()
	root.add_child(reentrant_client)
	var reentrant_bridge := Bridge.new()
	reentrant_client._bridge = reentrant_bridge
	reentrant_client._platform_override = "iOS"
	var reentrant_res := await reentrant_client.nux_present(NuxSource.app_bundle("welcome"))
	check(reentrant_res.ok and reentrant_res.handle != null, "Reentrant detach session starts")
	var reentrant_out: Array = []
	reentrant_res.handle.finished.connect(func(_o: NuxOutcome) -> void:
		_capture(reentrant_out, func(): return await reentrant_client.nux_present(NuxSource.app_bundle("second"))))
	root.remove_child(reentrant_client)
	await process_frame
	var present_after_detach := reentrant_bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "nuxPresent")
	check(present_after_detach.size() == 1 and reentrant_out.size() == 1 and not reentrant_out[0].ok and reentrant_out[0].error.code == "sdkShutdown", "Reentrant nux_present during _exit_tree is blocked without dispatching after nuxDetach")
	reentrant_client.free()

	# nuxPresent operationTimeout dispatches reconciling nuxDismiss(reason='present_timeout').
	bridge.hold = "nuxPresent"
	var timeout_present_out: Array = []
	_capture(timeout_present_out, func(): return await Nux.present(NuxSource.app_bundle("welcome")))
	await process_frame
	for pending: RefCounted in client._nux_pending.values():
		pending.deadline = 0
	await process_frame
	bridge.hold = ""
	var timeout_dismisses := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "nuxDismiss" and r.arguments.get("reason") == "present_timeout")
	check(timeout_present_out.size() == 1 and not timeout_present_out[0].ok and timeout_present_out[0].error.code == "operationTimeout" and timeout_dismisses.size() == 1, "nuxPresent timeout dispatches reconciling nuxDismiss(present_timeout)")

	Nux._set_client_for_tests(null)
	bridge.requests.clear()
	var options := NuxieOptions.new()
	options.ios_api_key = "public-test-key"
	var controller := Controller.new()
	options.billing = NuxieBilling.external(controller)
	var published_customers: Array[String] = []
	var ready_feature_statuses: Array[int] = []
	client.features_changed.connect(func(value: NuxieFeatureSnapshot) -> void:
		if value.kind == NuxieFeatureState.Kind.READY:
			published_customers.append(value.customer_id)
			ready_feature_statuses.append(client.get_status().kind))
	check((await client.configure(options)).ok, "Configure")
	check(client.get_feature_state("premium").access.allowed, "Initial access")
	check(ready_feature_statuses == [NuxieStatus.Kind.READY], "Initial feature notification arrives after command readiness")
	var exposed := client.get_feature_state("premium")
	exposed.access.allowed = false
	check(client.get_feature_state("premium").access.allowed, "Returned access cannot mutate cache")
	check((await client.configure(options)).ok, "Equivalent setup")
	var conflict := NuxieOptions.new()
	conflict.ios_api_key = "different"
	check(not (await client.configure(conflict)).ok, "Conflicting setup")
	check((await client.identify("player")).ok, "Identify")
	check(client.get_feature_snapshot().revision == "3", "Newest snapshot preceding identity completion retained")
	check(client.get_feature_snapshot().customer_id == "player", "Coherent snapshot customer")
	var ready_diag := client.diagnose()
	check(ready_diag.sdk_version == "0.12.0" and ready_diag.status == "ready" and ready_diag.configured and ready_diag.distinct_id == "player" and ready_diag.feature_count == 1 and ready_diag.platform == "iOS" and ready_diag.hints.is_empty(), "diagnose() reports healthy ready state with zero hints")
	ready_diag.hints.append("mutated")
	check(client.diagnose().hints.is_empty(), "diagnose() returns a detached hints array")
	var denied := await client.check_feature("energy")
	check(denied.ok and not denied.value.allowed and denied.value.is_metered and denied.value.feature_id == "energy", "Denial is a successful query")
	check(client.get_feature_state("premium").access.allowed, "Scoped query does not replace global snapshot")
	var command := NuxieFeatureCommand.new()
	command.operation = "persisted-action"
	var spent := await client.spend_feature("energy", command)
	check(spent.ok and spent.value.spent and spent.value.balance == 0 and spent.value.operation == "persisted-action", "Last unit is a successful spend")
	command.amount = 0
	check(not (await client.spend_feature("energy", command)).ok, "Reject zero amount")
	check((await client.refresh_features()).ok, "Refresh features")
	check((await client.navigate("https://example.com/offer")).ok, "Navigate routes URL")
	check(not (await client.navigate("")).ok, "Reject empty navigate URL")
	var can_handle := await client.can_handle_web_claim_url("https://demo.nuxie.app/r/tok_1")
	check(can_handle.ok and can_handle.value, "can_handle_web_claim_url matches claim URL")
	var dl_empty := await client.handle_deep_link("https://demo.nuxie.app/home")
	check(dl_empty.ok and dl_empty.value == null, "handle_deep_link returns null for non-claim URL")
	var dl_hit := await client.handle_deep_link("https://demo.nuxie.app/r/tok_1")
	check(dl_hit.ok and dl_hit.value != null and dl_hit.value.web_context != null and dl_hit.value.web_context.quiz_answers.get("goal") == "focus" and dl_hit.value.customer_properties.get("goal") == "focus" and not dl_hit.value.is_web_session_return, "handle_deep_link decodes claim context and customer properties")
	var intent_res := await client.handle_intent("claim")
	check(intent_res.ok and intent_res.value == null, "handle_intent returns null when no claim")
	var redeemed_url := await client.redeem_web_claim_url("https://demo.nuxie.app/r/tok_session")
	check(redeemed_url.ok and redeemed_url.value.is_web_session_return and redeemed_url.value.session_id == "wss_1" and redeemed_url.value.authored_experience_id == "auth_paywall" and redeemed_url.value.return_route == "post_checkout" and redeemed_url.value.return_params == {"plan": "annual"} and redeemed_url.value.return_mode == "push" and redeemed_url.value.persisted_state.get("step") == 3 and not redeemed_url.value.cancelled, "redeem_web_claim_url decodes web session return")
	var invalid_claim_url := await client.redeem_web_claim_url("https://demo.nuxie.app/home")
	check(not invalid_claim_url.ok and invalid_claim_url.error.is_web_funnel_error and invalid_claim_url.error.code == "invalid_url", "redeem_web_claim_url surfaces invalid_url")
	var redeemed_tok := await client.redeem_web_claim_token("tok_cancel")
	check(redeemed_tok.ok and redeemed_tok.value.is_web_session_return and redeemed_tok.value.session_id == "wss_1" and redeemed_tok.value.return_mode == "replace" and redeemed_tok.value.cancelled, "redeem_web_claim_token decodes cancelled web session return")
	var claim_events: Array = []
	client.web_claim_redeemed.connect(func(r: NuxieWebClaimRedemption) -> void: claim_events.append(r.session_id))
	bridge.event("webClaimRedeemed", {"identityGeneration": "0", "status": "redeemed", "outcome": "same_person", "kind": "web_session_return", "sessionId": "wss_stale"})
	await process_frame
	check(claim_events.is_empty(), "Stale identityGeneration web_claim_redeemed is dropped")
	bridge.event("webClaimRedeemed", {"identityGeneration": client._snapshot.get("identityGeneration", "0"), "status": "redeemed", "outcome": "same_person", "kind": "web_session_return", "sessionId": "wss_1", "returnRoute": "thanks", "returnMode": "go", "cancelled": false})
	await process_frame
	check(claim_events == ["wss_1"], "web_claim_redeemed signal emits")
	var claim_failures: Array = []
	client.web_claim_failed.connect(func(e: NuxieError) -> void: claim_failures.append(e))
	bridge.event("webClaimFailed", {"identityGeneration": "0", "code": "claim_expired", "message": "Stale", "isWebFunnelError": true, "statusCode": 410, "isRetryable": false})
	await process_frame
	check(claim_failures.is_empty(), "Stale identityGeneration web_claim_failed is dropped")
	bridge.event("webClaimFailed", {"identityGeneration": client._snapshot.get("identityGeneration", "0"), "code": "claim_expired", "message": "Claim expired", "isWebFunnelError": true, "statusCode": 410, "manageUrl": "https://demo.nuxie.app/manage", "retryAfterMs": 1500, "isRetryable": false})
	await process_frame
	check(claim_failures.size() == 1 and claim_failures[0].code == "claim_expired" and claim_failures[0].is_web_funnel_error and claim_failures[0].status_code == 410 and claim_failures[0].retry_after_ms == 1500, "web_claim_failed signal emits structured error")
	check(not Wire.web_claim_redemption({"status": "redeemed", "outcome": "same_person", "kind": "web_claim", "features": {"pro": {"active": "false", "unlimited": false}}}), "Reject malformed nested feature types")
	check(not Wire.web_claim_redemption({"status": "redeemed", "outcome": "same_person", "kind": "web_claim", "isWebSessionReturn": "yes"}), "Reject non-boolean isWebSessionReturn")
	check(not Wire.web_claim_redemption({"status": "redeemed", "outcome": "same_person", "kind": "web_claim", "cancelled": "no"}), "Reject non-boolean cancelled")
	check(not Wire.web_claim_redemption({"status": "redeemed", "outcome": "same_person", "kind": "web_claim", "returnMode": "pop"}), "Reject unknown returnMode")
	check(not Wire.web_claim_redemption({"status": "redeemed", "outcome": "same_person", "kind": "web_claim", "returnParams": {"a": 1}}), "Reject non-string returnParams")
	check(not Wire.web_session_request({}), "Reject empty web session request")
	check(not Wire.web_session_request({"targetRoute": "checkout"}), "Reject targetRoute without experience identifier")
	check(Wire.web_session_request({"productId": "price_yearly"}), "Accept product-only web session request")
	check(not Wire.web_session({"sessionId": "wss_1", "sessionUrl": "https://demo.nuxie.app/s/1", "expiresAtMs": -1}), "Reject negative web session expiry")
	check(not Wire.web_session_status({"sessionId": "wss_1", "status": "unknown", "expiresAtMs": 1800000600000}), "Reject unknown web session lifecycle status")
	check(not Wire.web_funnel_error({"code": "", "message": "bad"}), "Reject empty web funnel error code")
	var expired_res := await client.redeem_web_claim_token("tok_expired")
	check(not expired_res.ok and expired_res.error.is_web_funnel_error and expired_res.error.status_code == 410 and expired_res.error.manage_url == "https://demo.nuxie.app/manage" and expired_res.error.retry_after_ms == 2500 and not expired_res.error.is_retryable, "Structured WebFunnelError fields parsed")
	var ws_req := NuxieWebSessionRequest.new()
	ws_req.authored_experience_id = "auth_paywall"
	ws_req.target_route = "checkout"
	ws_req.target_params = {"plan": "yearly"}
	ws_req.target_query = "coupon=SAVE20"
	ws_req.persisted_state = {"plan": "yearly", "annual": true, "steps": [1, 2], "meta": {"cleared": null}, "tiny": 1e-40, "precise": 1.234567890123456}
	ws_req.product_id = "price_yearly"
	ws_req.locale = "en-US"
	ws_req.customer_email = "alice@example.com"
	var prepared := await client.prepare_web_session(ws_req)
	check(prepared.ok and prepared.value.session_id == "wss_1" and prepared.value.session_url == "https://demo.nuxie.app/s/wss_1" and prepared.value.precreated_stripe_session_id == "cs_test_1", "prepare_web_session returns session")
	var prep_reqs := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "prepareWebSession")
	var prep_decoded: Dictionary = JSON.parse_string(prep_reqs[-1].arguments.request)
	check(prep_decoded.persistedState.tiny > 0.0 and abs(prep_decoded.persistedState.precise - 1.234567890123456) < 1e-15, "prepare_web_session preserves float precision in persisted_state")
	var opened_prepared := await client.open_web_session(prepared.value)
	check(opened_prepared.ok and opened_prepared.value.session_id == "wss_1", "open_web_session opens prepared session")
	var opened_request := await client.open_web_session(ws_req)
	check(opened_request.ok and opened_request.value.session_id == "wss_2" and opened_request.value.precreated_stripe_session_id == null, "open_web_session opens request")
	var open_reqs := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "openWebSession" and r.arguments.has("request"))
	var open_decoded: Dictionary = JSON.parse_string(open_reqs[-1].arguments.request)
	check(open_decoded.persistedState.tiny > 0.0 and abs(open_decoded.persistedState.precise - 1.234567890123456) < 1e-15, "open_web_session(request) preserves float precision in persisted_state")
	var bad_req := NuxieWebSessionRequest.new()
	bad_req.target_route = "checkout"
	check(not (await client.prepare_web_session(bad_req)).ok, "prepare_web_session rejects target_route without experience ID")
	check(not (await client.open_web_session("invalid")).ok, "open_web_session rejects unsupported argument type")
	var ws_status := await client.get_web_session_status("wss_1")
	check(ws_status.ok and ws_status.value.session_id == "wss_1" and ws_status.value.status == "completed" and ws_status.value.authored_experience_id == "auth_paywall" and ws_status.value.target_route == "checkout" and ws_status.value.return_route == "thanks" and ws_status.value.return_params == {"tier": "pro"} and ws_status.value.return_mode == "go" and ws_status.value.persisted_state.get("step") == 4 and ws_status.value.claim_token == "tok_reconcile" and ws_status.value.completed_at_ms == 1800000300000, "get_web_session_status decodes lifecycle status")
	var mismatched_status := await client.get_web_session_status("wss_mismatch")
	check(not mismatched_status.ok and mismatched_status.error.code == "invalidResponse", "get_web_session_status rejects mismatched sessionId")
	check(not (await client.get_web_session_status("   ")).ok, "get_web_session_status rejects blank session ID")
	check((await client.reconcile_pending_web_session()).ok, "reconcile_pending_web_session succeeds")
	check(Wire.compare("18446744073709551615", "9223372036854775807") > 0, "Exact unsigned comparison")
	check(not Wire.decimal("18446744073709551616"), "Reject overflow")
	check(not Wire.valid_json({"value": INF}), "Reject nonfinite JSON")
	var cyclic: Array = []
	cyclic.append(cyclic)
	check(not Wire.valid_json(cyclic), "Reject cyclic JSON")
	cyclic.clear()
	bridge.event("features", bridge.snapshot("99"), "old-session")
	await process_frame
	check(client.get_feature_snapshot().revision == "3", "Old session ignored")
	bridge.event("purchase", {"requestId": "checkout-1", "deadlineMs": Time.get_unix_time_from_system() * 1000 + 60000, "product": {"storeProductId": "sku"}})
	bridge.event("purchase", {"requestId": "checkout-1", "deadlineMs": Time.get_unix_time_from_system() * 1000 + 60000, "product": {"storeProductId": "sku"}})
	await process_frame
	await process_frame
	check(controller.count == 1, "Duplicate checkout starts once")
	var replies := bridge.requests.filter(func(r: Dictionary) -> bool: return r.method == "completePurchase")
	check(replies.size() == 1 and replies[0].requestId != replies[0].arguments.requestId, "Purchase completion has independent correlation ID")
	paused = true
	check((await client.trigger("paused_game")).ok, "Dispatcher runs while SceneTree paused")
	paused = false
	bridge.malformed = true
	check(not (await client.trigger("bad_response")).ok, "Malformed matching response settles")
	bridge.malformed = false
	var waiter := Waiter.new()
	waiter.finish({"result": 1})
	waiter.finish({"result": 2})
	check((await waiter.wait()).result == 1 and (await waiter.wait()).result == 1, "Late awaits and duplicate settlement")
	check(bridge.java_checks > 0, "Use Android JNI method introspection")
	var timeout_results: Array = []
	bridge.hold = "trigger"
	_capture.call(timeout_results, client.trigger.bind("timeout"))
	await process_frame
	for pending: RefCounted in client._pending.values():
		pending.deadline = 0
	await process_frame
	check(timeout_results.size() == 1 and timeout_results[0].error.code == "operationTimeout", "Missing native reply settles with timeout")
	var interrupted_results: Array = []
	_capture.call(interrupted_results, client.trigger.bind("shutdown_pending"))
	await process_frame
	bridge.hold = ""
	check((await client.shutdown()).ok, "Shutdown")
	check(interrupted_results.size() == 1 and interrupted_results[0].error.code == "sdkShutdown", "Shutdown settles outstanding commands")
	check(client.get_feature_state("premium").kind == NuxieFeatureState.Kind.UNKNOWN, "Shutdown invalidates access")
	check((await client.configure(options)).ok, "Reconfigure")
	var expired_session: String = client._session
	bridge.shutdown_error = "sessionExpired"
	var expired_shutdown := await client.shutdown()
	check(not expired_shutdown.ok and expired_shutdown.error.code == "sessionExpired", "An expired session does not prove native teardown")
	check(client.get_status().kind == NuxieStatus.Kind.FAILED and client._session == expired_session, "Unconfirmed teardown retains recovery ownership")
	bridge.shutdown_error = ""
	check((await client.shutdown()).ok and (await client.configure(options)).ok, "Explicit native acknowledgement permits reconfiguration")
	for native_completed in [false, true]:
		bridge.hold = "shutdown"
		var failed_shutdown: Array = []
		var retained_session: String = client._session
		var invalidated: Array[int] = []
		var shutting_down_access: Array[int] = []
		var feature_listener := func(value: NuxieFeatureSnapshot) -> void: invalidated.append(value.kind)
		var status_listener := func(value: NuxieStatus) -> void:
			if value.kind == NuxieStatus.Kind.SHUTTING_DOWN:
				shutting_down_access.append(client.get_feature_state("premium").kind)
		client.features_changed.connect(feature_listener)
		client.status_changed.connect(status_listener)
		_capture.call(failed_shutdown, client.shutdown)
		check(shutting_down_access == [NuxieFeatureState.Kind.UNKNOWN], "Shutdown status observers see revoked authority")
		check(invalidated == [NuxieFeatureState.Kind.UNKNOWN] and client.get_feature_state("premium").kind == NuxieFeatureState.Kind.UNKNOWN, "Pending shutdown immediately publishes and exposes unknown access")
		client.features_changed.disconnect(feature_listener)
		client.status_changed.disconnect(status_listener)
		await process_frame
		for pending: RefCounted in client._pending.values():
			pending.deadline = 0
		await process_frame
		check(failed_shutdown.size() == 1 and failed_shutdown[0].error.code == "operationTimeout", "Shutdown timeout settles")
		check(client.get_status().kind == NuxieStatus.Kind.FAILED and client._session == retained_session, "Failed shutdown retains retry ownership")
		check(not (await client.configure(options)).ok, "Reconfiguration waits for confirmed detach")
		bridge.hold = ""
		if native_completed:
			bridge.session = ""
		check((await client.shutdown()).ok, "Retry explicitly confirms native teardown")
		check(bridge.requests[-1].method == "shutdown" and bridge.requests[-1].arguments.session == retained_session, "Retry sends the retained native session")
		check((await client.configure(options)).ok, "Configure after recovered shutdown")
	await client.shutdown()
	for timeout in [false, true]:
		bridge.hold = "getIdentity"
		var setup_results: Array = []
		_capture.call(setup_results, client.configure.bind(options))
		await process_frame
		await process_frame
		_capture.call(setup_results, client.configure.bind(options))
		check(client.get_status().kind == NuxieStatus.Kind.CONFIGURING and setup_results.is_empty(), "Configure callers wait for initial identity hydration")
		if timeout:
			for pending: RefCounted in client._pending.values():
				pending.deadline = 0
		else:
			bridge.messages.append(JSON.stringify({"requestId": bridge.requests[-1].requestId, "error": {"code": "identityUnavailable", "message": "Identity query failed"}}))
		await process_frame
		await process_frame
		var expected_error := "operationTimeout" if timeout else "identityUnavailable"
		check(setup_results.size() == 2 and not setup_results[0].ok and not setup_results[1].ok and setup_results[0].error.code == expected_error and setup_results[1].error.code == expected_error, "Hydration failure reaches every configure caller")
		check(client.get_status().kind == NuxieStatus.Kind.FAILED and client.get_feature_state("premium").kind == NuxieFeatureState.Kind.UNKNOWN, "Hydration failure cannot report ready authority")
		bridge.hold = ""
		check((await client.shutdown()).ok, "Failed hydration keeps the native session available for shutdown")
	var shutdown_results: Array = []
	var shutdown_callback := func(status: NuxieStatus) -> void:
		if status.kind == NuxieStatus.Kind.CONFIGURING:
			_capture.call(shutdown_results, client.shutdown)
	client.status_changed.connect(shutdown_callback)
	var configure_interrupted := await client.configure(options)
	await process_frame
	check(not configure_interrupted.ok and client.get_status().kind == NuxieStatus.Kind.UNCONFIGURED, "Reentrant shutdown cannot leave native setup attached")
	client.status_changed.disconnect(shutdown_callback)
	check(not published_customers.has(""), "Every admitted authority includes its customer")
	bridge.bad_snapshot = true
	check(not (await client.configure(options)).ok, "Null native snapshot settles configuration")
	check(client.get_status().kind == NuxieStatus.Kind.FAILED, "Malformed setup publishes failed status")
	await client.shutdown()
	client.queue_free()
	await process_frame
	print("Godot client checks: %d, failures: %d" % [checks, failures])
	quit(1 if failures else 0)
