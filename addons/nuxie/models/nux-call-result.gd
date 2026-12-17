class_name NuxCallResult
extends RefCounted

enum Kind { OK, FIELDS, FAILURE }
enum FailureCode { OFFLINE, TIMEOUT, REFUSED, SHAPE, ERROR }

var kind: Kind = Kind.OK
var value: NuxValue
var field_values: Array = []
var failure_code: FailureCode = FailureCode.ERROR
var reason: String = ""
var message: String = ""

static func ok(result_value: Variant = null) -> NuxCallResult:
	var out := NuxCallResult.new()
	out.kind = Kind.OK
	if result_value != null:
		out.value = result_value if result_value is NuxValue else NuxValue.from_variant(result_value)
	return out

static func fields(values: Array) -> NuxCallResult:
	var out := NuxCallResult.new()
	out.kind = Kind.FIELDS
	for item in values:
		out.field_values.append(item if item is NuxValue else NuxValue.from_variant(item))
	return out

static func failure(fail_reason: String, fail_message: String, code: FailureCode = FailureCode.ERROR) -> NuxCallResult:
	var out := NuxCallResult.new()
	out.kind = Kind.FAILURE
	out.failure_code = code
	out.reason = fail_reason if not fail_reason.is_empty() else "extern_failed"
	out.message = fail_message if not fail_message.is_empty() else "Extern handler failed"
	return out

func _validate() -> NuxieError:
	match kind:
		Kind.OK:
			if value != null:
				return value._validate()
			return null
		Kind.FIELDS:
			for item in field_values:
				if not item is NuxValue:
					return NuxieError.new("invalidValue", "NuxCallResult.fields items must be NuxValue")
				var err: NuxieError = item._validate()
				if err != null:
					return err
			return null
		Kind.FAILURE:
			return null
	return NuxieError.new("invalidValue", "Unknown NuxCallResult kind")

func _to_wire() -> Dictionary:
	match kind:
		Kind.OK:
			var out := {"kind": "ok"}
			if value != null:
				out["value"] = value.to_tagged()
			return out
		Kind.FIELDS:
			var arr: Array = []
			for item in field_values:
				arr.append(item.to_tagged())
			return {"kind": "fields", "fields": arr}
		Kind.FAILURE:
			var code_wire: String = ["offline", "timeout", "refused", "shape", "error"][failure_code]
			return {"kind": "failure", "code": code_wire, "reason": reason, "message": message}
	return {"kind": "ok"}
