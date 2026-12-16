class_name NuxieUsageReceipt
extends RefCounted

var feature_id: String
var operation: String
var amount: int
var spent: bool
var reason: Variant
var balance: int
var unlimited: bool

func _init(data: Dictionary = {}) -> void:
	var copy := data.duplicate(true)
	feature_id = copy.get("featureId", "")
	operation = copy.get("operation", "")
	amount = int(copy.get("amount", 0))
	spent = copy.get("spent", false)
	reason = copy.get("reason", null)
	balance = int(copy.get("balance", 0))
	unlimited = copy.get("unlimited", false)
