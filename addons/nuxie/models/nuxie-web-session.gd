class_name NuxieWebSession
extends RefCounted

var session_id: String = ""
var session_url: String = ""
var expires_at_ms: int = 0
var precreated_stripe_session_id: Variant = null

func _init(data: Dictionary = {}) -> void:
	session_id = str(data.get("sessionId", ""))
	session_url = str(data.get("sessionUrl", ""))
	expires_at_ms = int(data.get("expiresAtMs", 0))
	precreated_stripe_session_id = data.get("precreatedStripeSessionId")
