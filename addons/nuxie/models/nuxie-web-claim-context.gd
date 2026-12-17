class_name NuxieWebClaimContext
extends RefCounted

var experience_id: Variant = null
var product_id: Variant = null
var return_screen: Variant = null
var quiz_answers: Dictionary = {}
var attribution: Dictionary = {}
var values: Dictionary = {}

func _init(data: Dictionary = {}) -> void:
	experience_id = data.get("experienceId")
	product_id = data.get("productId")
	return_screen = data.get("returnScreen")
	if data.get("quizAnswers") is Dictionary:
		quiz_answers = data.quizAnswers.duplicate(true)
	if data.get("attribution") is Dictionary:
		attribution = data.attribution.duplicate(true)
	if data.get("values") is Dictionary:
		values = data.values.duplicate(true)
