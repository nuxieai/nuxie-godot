class_name NuxieWebClaimResult
extends NuxieResult

var value: NuxieWebClaimRedemption

func _init(data: NuxieWebClaimRedemption = null, failure: NuxieError = null) -> void:
	super(failure)
	value = data
