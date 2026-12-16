class_name NuxieFeatureAccess
extends RefCounted

var feature_id: String
var allowed: bool
var is_metered: bool
var unlimited: bool
var balance: Variant
var ends_at_ms: Variant
var stale_at_ms: Variant

func _init(data: Dictionary = {}) -> void:
	var copy := data.duplicate(true)
	feature_id = copy.get("featureId", "")
	allowed = copy.get("allowed", false)
	is_metered = copy.get("isMetered", false)
	unlimited = copy.get("unlimited", false)
	var raw_balance: Variant = copy.get("balance", null)
	balance = null if raw_balance == null else int(raw_balance)
	var raw_ends: Variant = copy.get("endsAtMs", null)
	ends_at_ms = null if raw_ends == null else int(raw_ends)
	var raw_stale: Variant = copy.get("staleAtMs", null)
	stale_at_ms = null if raw_stale == null else int(raw_stale)

func can_afford(required_balance: int = 1) -> bool:
	if not allowed:
		return false
	if not is_metered or unlimited:
		return true
	return (0 if balance == null else int(balance)) >= maxi(1, required_balance)
