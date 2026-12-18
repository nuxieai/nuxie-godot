extends RefCounted

const MAX_QUANTITY: int = 9007199254740991
const MAX_INT32: int = 2147483647

static func valid_json(value: Variant, depth: int = 0) -> bool:
	if depth > 32:
		return false
	match typeof(value):
		TYPE_NIL, TYPE_BOOL, TYPE_STRING:
			return true
		TYPE_INT:
			return value >= -MAX_QUANTITY and value <= MAX_QUANTITY
		TYPE_FLOAT:
			return is_finite(value)
		TYPE_ARRAY:
			for item: Variant in value:
				if not valid_json(item, depth + 1):
					return false
			return true
		TYPE_DICTIONARY:
			for key: Variant in value:
				if not key is String or not valid_json(value[key], depth + 1):
					return false
			return true
	return false

static func decimal(value: Variant) -> bool:
	if not value is String or value.is_empty() or value.length() > 20:
		return false
	if value.length() > 1 and value[0] == "0":
		return false
	for code in value.to_utf8_buffer():
		if code < 48 or code > 57:
			return false
	return value.length() < 20 or value <= "18446744073709551615"

static func compare(a: String, b: String) -> int:
	if a.length() != b.length():
		return 1 if a.length() > b.length() else -1
	return 0 if a == b else (1 if a > b else -1)

static func object(value: Variant) -> Dictionary:
	if value is String:
		value = JSON.parse_string(value)
	return value if value is Dictionary else {}

static func whole_number(value: Variant) -> bool:
	if value is int:
		return true
	return value is float and is_finite(value) and floor(value) == value

static func access(data: Dictionary) -> bool:
	return data.get("featureId") is String and data.get("allowed") is bool and data.get("isMetered") is bool and data.get("unlimited") is bool and (data.get("balance") == null or whole_number(data.balance)) and (data.get("endsAtMs") == null or whole_number(data.endsAtMs)) and (data.get("staleAtMs") == null or whole_number(data.staleAtMs))

static func snapshot(data: Dictionary) -> bool:
	if not decimal(data.get("identityGeneration")) or not decimal(data.get("revision")) or not data.get("state") in ["unknown", "ready", "reconciling"] or not data.get("all") is Dictionary:
		return false
	for key: Variant in data.all:
		if not key is String or not data.all[key] is Dictionary or not access(data.all[key]):
			return false
	return true

static func identity(data: Dictionary) -> bool:
	return data.get("distinctId") is String and not data.distinctId.is_empty() and data.get("anonymousId") is String and not data.anonymousId.is_empty() and data.get("isIdentified") is bool

static func receipt(data: Dictionary, feature: String, operation: String, amount: int) -> bool:
	return data.get("featureId") == feature and data.get("operation") == operation and whole_number(data.get("amount")) and int(data.amount) == amount and data.get("spent") is bool and (data.get("reason") == null or data.get("reason") is String) and whole_number(data.get("balance")) and data.get("unlimited") is bool

static func valid_scalars(data: Variant) -> bool:
	if not data is Dictionary:
		return false
	for key: Variant in data:
		if not key is String:
			return false
		var item: Variant = data[key]
		match typeof(item):
			TYPE_STRING, TYPE_BOOL:
				pass
			TYPE_INT:
				if item < -MAX_QUANTITY or item > MAX_QUANTITY:
					return false
			TYPE_FLOAT:
				if not is_finite(item):
					return false
			_:
				return false
	return true

static func _nullable_string(value: Variant) -> bool:
	return value == null or value is String

static func valid_string_map(value: Variant, require_non_empty_keys: bool = false) -> bool:
	if not value is Dictionary:
		return false
	for key: Variant in value:
		if not key is String or (require_non_empty_keys and key.is_empty()) or not value[key] is String:
			return false
	return true

static func _json_object(value: Variant) -> bool:
	return value is Dictionary and valid_json(value)

static func _nullable_return_mode(value: Variant) -> bool:
	return value == null or (value is String and value in ["push", "replace", "go"])

static func _non_negative_whole_number(value: Variant) -> bool:
	return whole_number(value) and value >= 0 and value <= MAX_QUANTITY

static func web_funnel_error(data: Dictionary) -> bool:
	if not (data.get("code") is String and not data.code.is_empty()):
		return false
	if data.has("message") and not data.get("message") is String:
		return false
	if data.has("isWebFunnelError") and not data.get("isWebFunnelError") is bool:
		return false
	if data.has("isRetryable") and not data.get("isRetryable") is bool:
		return false
	if data.get("statusCode") != null and not whole_number(data.get("statusCode")):
		return false
	if not _nullable_string(data.get("manageUrl")):
		return false
	if data.get("retryAfterMs") != null and not _non_negative_whole_number(data.get("retryAfterMs")):
		return false
	return true

static func web_claim_redemption(data: Dictionary) -> bool:
	if not (data.get("status") is String and data.get("outcome") is String and data.get("kind") is String):
		return false
	if data.has("isWebSessionReturn") and not data.get("isWebSessionReturn") is bool:
		return false
	if data.has("cancelled") and not data.get("cancelled") is bool:
		return false
	if not (
		_nullable_string(data.get("personId"))
		and _nullable_string(data.get("verifiedEmail"))
		and _nullable_string(data.get("stripeCustomerId"))
		and _nullable_string(data.get("authoredExperienceId"))
		and _nullable_string(data.get("returnRoute"))
		and _nullable_string(data.get("sessionId"))
	):
		return false
	if not _nullable_return_mode(data.get("returnMode")):
		return false
	if data.get("returnParams") != null and not valid_string_map(data.get("returnParams")):
		return false
	if data.get("persistedState") != null and not _json_object(data.get("persistedState")):
		return false
	if data.get("customerProperties") != null and not _json_object(data.get("customerProperties")):
		return false
	var entitlements: Variant = data.get("entitlements")
	if entitlements != null:
		if not entitlements is Dictionary:
			return false
		for key: Variant in entitlements:
			if not key is String or not entitlements[key] is bool:
				return false
	var features: Variant = data.get("features")
	if features != null:
		if not features is Dictionary:
			return false
		for key: Variant in features:
			if not key is String or not features[key] is Dictionary:
				return false
			var f: Dictionary = features[key]
			if not (f.get("active") is bool and f.get("unlimited") is bool):
				return false
			if f.get("balance") != null and not whole_number(f.get("balance")):
				return false
			if f.get("endsAtMs") != null and not whole_number(f.get("endsAtMs")):
				return false
	var ctx: Variant = data.get("webContext")
	if ctx != null:
		if not ctx is Dictionary:
			return false
		if not (_nullable_string(ctx.get("experienceId")) and _nullable_string(ctx.get("productId")) and _nullable_string(ctx.get("returnScreen"))):
			return false
		if ctx.get("quizAnswers") != null and not valid_scalars(ctx.get("quizAnswers")):
			return false
		if ctx.get("values") != null and not valid_scalars(ctx.get("values")):
			return false
		if ctx.get("attribution") != null and not valid_string_map(ctx.get("attribution")):
			return false
	return true

static func web_session_request(data: Dictionary) -> bool:
	if not (
		_nullable_string(data.get("authoredExperienceId"))
		and _nullable_string(data.get("experienceId"))
		and _nullable_string(data.get("experienceVersionId"))
		and _nullable_string(data.get("targetRoute"))
		and _nullable_string(data.get("targetQuery"))
		and _nullable_string(data.get("productId"))
		and _nullable_string(data.get("locale"))
		and _nullable_string(data.get("customerEmail"))
	):
		return false
	if data.get("targetParams") != null and not valid_string_map(data.get("targetParams"), true):
		return false
	if data.get("persistedState") != null and not _json_object(data.get("persistedState")):
		return false
	var has_route: bool = data.get("targetRoute") is String and not str(data.get("targetRoute", "")).strip_edges().is_empty()
	var has_product: bool = data.get("productId") is String and not str(data.get("productId", "")).strip_edges().is_empty()
	if not has_route and not has_product:
		return false
	if has_route:
		var has_authored: bool = data.get("authoredExperienceId") is String and not str(data.get("authoredExperienceId", "")).strip_edges().is_empty()
		var has_exp: bool = data.get("experienceId") is String and not str(data.get("experienceId", "")).strip_edges().is_empty()
		if not has_authored and not has_exp:
			return false
	return true

static func web_session(data: Dictionary) -> bool:
	return (
		data.get("sessionId") is String
		and not data.sessionId.strip_edges().is_empty()
		and data.get("sessionUrl") is String
		and not data.sessionUrl.strip_edges().is_empty()
		and _non_negative_whole_number(data.get("expiresAtMs"))
		and _nullable_string(data.get("precreatedStripeSessionId"))
	)

static func web_session_status(data: Dictionary) -> bool:
	if not (data.get("sessionId") is String and not data.sessionId.strip_edges().is_empty()):
		return false
	if not (data.get("status") is String and data.status in ["prepared", "opened", "completed", "cancelled", "expired"]):
		return false
	if not (
		_nullable_string(data.get("authoredExperienceId"))
		and _nullable_string(data.get("targetRoute"))
		and _nullable_string(data.get("returnRoute"))
		and _nullable_string(data.get("claimToken"))
	):
		return false
	if data.get("returnParams") != null and not valid_string_map(data.get("returnParams")):
		return false
	if not _nullable_return_mode(data.get("returnMode")):
		return false
	if data.get("persistedState") != null and not _json_object(data.get("persistedState")):
		return false
	if data.get("completedAtMs") != null and not _non_negative_whole_number(data.get("completedAtMs")):
		return false
	return _non_negative_whole_number(data.get("expiresAtMs"))
