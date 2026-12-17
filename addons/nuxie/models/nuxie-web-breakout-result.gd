class_name NuxieWebBreakoutResult
extends NuxieResult

var value: NuxieWebBreakoutSession

func _init(data: NuxieWebBreakoutSession = null, failure: NuxieError = null) -> void:
	super(failure)
	value = data
