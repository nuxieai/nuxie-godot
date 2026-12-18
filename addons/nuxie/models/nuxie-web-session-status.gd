class_name NuxieWebSessionStatus
extends RefCounted

var session_id: String = ""
var status: String = ""
var authored_experience_id: Variant = null
var target_route: Variant = null
var return_route: Variant = null
var return_params: Variant = null
var return_mode: Variant = null
var persisted_state: Variant = null
var claim_token: Variant = null
var completed_at_ms: Variant = null
var expires_at_ms: int = 0

func _init(data: Dictionary = {}) -> void:
	session_id = str(data.get("sessionId", ""))
	status = str(data.get("status", ""))
	authored_experience_id = data.get("authoredExperienceId")
	target_route = data.get("targetRoute")
	return_route = data.get("returnRoute")
	return_params = data.returnParams.duplicate(true) if data.get("returnParams") is Dictionary else null
	return_mode = data.get("returnMode")
	persisted_state = data.persistedState.duplicate(true) if data.get("persistedState") is Dictionary else null
	claim_token = data.get("claimToken")
	completed_at_ms = int(data.completedAtMs) if data.get("completedAtMs") != null else null
	expires_at_ms = int(data.get("expiresAtMs", 0))
