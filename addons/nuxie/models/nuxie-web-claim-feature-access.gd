class_name NuxieWebClaimFeatureAccess
extends RefCounted

var active: bool = false
var unlimited: bool = false
var balance: Variant = null
var ends_at_ms: Variant = null

func _init(data: Dictionary = {}) -> void:
	active = bool(data.get("active", false))
	unlimited = bool(data.get("unlimited", false))
	balance = int(data.balance) if data.get("balance") != null else null
	ends_at_ms = int(data.endsAtMs) if data.get("endsAtMs") != null else null
