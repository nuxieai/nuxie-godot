class_name NuxieWebBreakoutSession
extends RefCounted

var breakout_id: String = ""
var entry_url: String = ""
var expires_at_ms: int = 0

func _init(data: Dictionary = {}) -> void:
	breakout_id = str(data.get("breakoutId", ""))
	entry_url = str(data.get("entryUrl", ""))
	expires_at_ms = int(data.get("expiresAtMs", 0))
