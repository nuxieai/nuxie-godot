class_name NuxPresentResult
extends RefCounted

var ok: bool
var handle: NuxPresentationHandle
var error: NuxieError

func _init(presentation_handle: NuxPresentationHandle = null, failure: NuxieError = null) -> void:
	handle = presentation_handle
	error = failure
	ok = failure == null and presentation_handle != null
