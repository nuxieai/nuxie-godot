class_name NuxStoreOffer
extends RefCounted

enum Kind { FREE_TRIAL, PAY_AS_YOU_GO, PAY_UP_FRONT }

var kind: Kind = Kind.FREE_TRIAL
var price: String = ""
var period: String = ""
var has_units: bool = false
var units: float = 0.0
var has_periods: bool = false
var periods: float = 0.0
var eligible: bool = true

func _init(
	offer_kind: Kind = Kind.FREE_TRIAL,
	offer_price: String = "",
	offer_period: String = "",
	offer_units: Variant = null,
	offer_periods: Variant = null,
	is_eligible: bool = true
) -> void:
	kind = offer_kind
	price = offer_price
	period = offer_period
	if offer_units != null:
		has_units = true
		units = float(offer_units)
	if offer_periods != null:
		has_periods = true
		periods = float(offer_periods)
	eligible = is_eligible

func _to_wire() -> Dictionary:
	var kind_wire: String = ["free_trial", "pay_as_you_go", "pay_up_front"][kind]
	var out := {"kind": kind_wire, "eligible": eligible}
	if not price.is_empty():
		out["price"] = price
	if not period.is_empty():
		out["period"] = period
	if has_units:
		out["units"] = units
	if has_periods:
		out["periods"] = periods
	return out
