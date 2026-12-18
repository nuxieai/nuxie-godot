class_name NuxieWebSessionStatusResult
extends NuxieResult

var value: NuxieWebSessionStatus

func _init(data: NuxieWebSessionStatus = null, failure: NuxieError = null) -> void:
	super(failure)
	value = data
