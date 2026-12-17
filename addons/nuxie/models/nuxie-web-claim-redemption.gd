class_name NuxieWebClaimRedemption
extends RefCounted

var status: String = ""
var outcome: String = ""
var kind: String = ""
var is_breakout_return: bool = false
var person_id: Variant = null
var verified_email: Variant = null
var stripe_customer_id: Variant = null
var entitlements: Dictionary = {}
var features: Dictionary = {}
var web_context: NuxieWebClaimContext = null
var breakout_id: Variant = null

func _init(data: Dictionary = {}) -> void:
	status = str(data.get("status", ""))
	outcome = str(data.get("outcome", ""))
	kind = str(data.get("kind", ""))
	is_breakout_return = bool(data.get("isBreakoutReturn", kind == "breakout_return"))
	person_id = data.get("personId")
	verified_email = data.get("verifiedEmail")
	stripe_customer_id = data.get("stripeCustomerId")
	if data.get("entitlements") is Dictionary:
		entitlements = data.entitlements.duplicate(true)
	if data.get("features") is Dictionary:
		for key: Variant in data.features:
			if key is String and data.features[key] is Dictionary:
				features[key] = NuxieWebClaimFeatureAccess.new(data.features[key])
	if data.get("webContext") is Dictionary:
		web_context = NuxieWebClaimContext.new(data.webContext)
	breakout_id = data.get("breakoutId")
