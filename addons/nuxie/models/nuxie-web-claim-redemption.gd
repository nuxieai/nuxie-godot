class_name NuxieWebClaimRedemption
extends RefCounted

var status: String = ""
var outcome: String = ""
var kind: String = ""
var is_web_session_return: bool = false
var person_id: Variant = null
var verified_email: Variant = null
var stripe_customer_id: Variant = null
var entitlements: Dictionary = {}
var features: Dictionary = {}
var customer_properties: Dictionary = {}
var web_context: NuxieWebClaimContext = null
var authored_experience_id: Variant = null
var return_route: Variant = null
var return_params: Variant = null
var return_mode: Variant = null
var persisted_state: Variant = null
var session_id: Variant = null
var cancelled: bool = false

func _init(data: Dictionary = {}) -> void:
	status = str(data.get("status", ""))
	outcome = str(data.get("outcome", ""))
	kind = str(data.get("kind", ""))
	is_web_session_return = bool(data.get("isWebSessionReturn", kind == "web_session_return"))
	person_id = data.get("personId")
	verified_email = data.get("verifiedEmail")
	stripe_customer_id = data.get("stripeCustomerId")
	if data.get("entitlements") is Dictionary:
		entitlements = data.entitlements.duplicate(true)
	if data.get("features") is Dictionary:
		for key: Variant in data.features:
			if key is String and data.features[key] is Dictionary:
				features[key] = NuxieWebClaimFeatureAccess.new(data.features[key])
	if data.get("customerProperties") is Dictionary:
		customer_properties = data.customerProperties.duplicate(true)
	if data.get("webContext") is Dictionary:
		web_context = NuxieWebClaimContext.new(data.webContext)
	authored_experience_id = data.get("authoredExperienceId")
	return_route = data.get("returnRoute")
	return_params = data.returnParams.duplicate(true) if data.get("returnParams") is Dictionary else null
	return_mode = data.get("returnMode")
	persisted_state = data.persistedState.duplicate(true) if data.get("persistedState") is Dictionary else null
	session_id = data.get("sessionId")
	cancelled = bool(data.get("cancelled", false))
