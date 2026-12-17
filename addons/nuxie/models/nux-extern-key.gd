class_name NuxExternKey
extends RefCounted

var library: String
var name: String

func _init(extern_name: String, extern_library: String = "") -> void:
	name = extern_name.strip_edges()
	library = extern_library.strip_edges()

func display_name() -> String:
	return name if library.is_empty() else "%s::%s" % [library, name]

func lookup_key() -> String:
	return "%s\u001f%s" % [library, name]

func _to_wire() -> Dictionary:
	var out := {"name": name}
	if not library.is_empty():
		out["library"] = library
	return out
