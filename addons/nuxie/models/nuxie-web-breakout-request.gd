class_name NuxieWebBreakoutRequest
extends RefCounted

var experience_id: String = ""
var product_id: String = ""
var variant_id: String = ""
var locale: String = ""
var screen_state: Dictionary = {}
var customer_email: String = ""

func _init(exp_id: String = "", prod_id: String = "") -> void:
	experience_id = exp_id
	product_id = prod_id
