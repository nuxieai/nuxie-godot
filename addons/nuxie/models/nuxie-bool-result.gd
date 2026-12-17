class_name NuxieBoolResult
extends NuxieResult

var value: bool = false

func _init(flag: bool = false, failure: NuxieError = null) -> void:
	super(failure)
	value = flag
