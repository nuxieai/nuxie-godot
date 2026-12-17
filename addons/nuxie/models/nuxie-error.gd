class_name NuxieError
extends RefCounted

var code: String
var message: String
var details: Dictionary
var is_web_funnel_error: bool = false
var status_code: Variant = null
var manage_url: String = ""
var retry_after_ms: Variant = null
var is_retryable: bool = false

func _init(error_code: String = "nativeError", error_message: String = "", error_details: Dictionary = {}) -> void:
	code = error_code
	message = error_message
	details = error_details.duplicate(true)
	is_web_funnel_error = bool(details.get("isWebFunnelError", false))
	if is_web_funnel_error:
		status_code = int(details.statusCode) if details.get("statusCode") != null else null
		manage_url = str(details.get("manageUrl", "")) if details.get("manageUrl") != null else ""
		retry_after_ms = int(details.retryAfterMs) if details.get("retryAfterMs") != null else null
		is_retryable = bool(details.get("isRetryable", false))
