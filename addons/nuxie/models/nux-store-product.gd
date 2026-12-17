class_name NuxStoreProduct
extends RefCounted

var id: String
var title: String
var price: String
var period: String
var per_month: String
var owned: bool
var offer: NuxStoreOffer

func _init(
	product_id: String = "",
	product_title: String = "",
	product_price: String = "",
	product_period: String = "",
	product_per_month: String = "",
	is_owned: bool = false,
	product_offer: NuxStoreOffer = null
) -> void:
	id = product_id
	title = product_title
	price = product_price
	period = product_period
	per_month = product_per_month
	owned = is_owned
	offer = product_offer

func _to_wire() -> Dictionary:
	var out := {
		"id": id,
		"title": title,
		"price": price,
		"period": period,
		"owned": owned,
	}
	if not per_month.is_empty():
		out["perMonth"] = per_month
	if offer != null:
		out["offer"] = offer._to_wire()
	return out
