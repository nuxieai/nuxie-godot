class_name NuxPublicKey
extends RefCounted

var key: String
var id: String

func _init(key_text: String, key_id: String = "") -> void:
	key = key_text
	id = key_id

func _to_wire() -> Dictionary:
	var out := {"key": key}
	if not id.strip_edges().is_empty():
		out["id"] = id
	return out
