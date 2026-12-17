class_name NuxExternCall
extends RefCounted

var library: String
var name: String
var awaited: bool
var arguments: Dictionary

func _init(extern_name: String, is_awaited: bool, args: Dictionary = {}, extern_library: String = "") -> void:
	name = extern_name
	awaited = is_awaited
	arguments = args
	library = extern_library

func key() -> NuxExternKey:
	return NuxExternKey.new(name, library)
