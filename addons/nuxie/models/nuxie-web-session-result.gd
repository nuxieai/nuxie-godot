class_name NuxieWebSessionResult
extends NuxieResult

var value: NuxieWebSession

func _init(data: NuxieWebSession = null, failure: NuxieError = null) -> void:
	super(failure)
	value = data
