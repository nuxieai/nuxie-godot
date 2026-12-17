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

static func web_claim_redemption(data: Dictionary) -> bool:
	return data.get("status") is String and data.get("outcome") is String and data.get("kind") is String

static func web_breakout_session(data: Dictionary) -> bool:
	return data.get("breakoutId") is String and not data.breakoutId.is_empty() and data.get("entryUrl") is String and not data.entryUrl.is_empty() and whole_number(data.get("expiresAtMs"))
