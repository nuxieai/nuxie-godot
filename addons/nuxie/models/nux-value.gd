class_name NuxValue
extends RefCounted

enum Kind { NULL, BOOL, NUMBER, STRING, DURATION_MS, MOMENT_MS, LIST, RECORD }

const MAX_DEPTH := 64

var kind: Kind = Kind.NULL
var bool_val: bool = false
var number_val: float = 0.0
var string_val: String = ""
var milliseconds_val: int = 0
var list_val: Array = []
var record_val: Dictionary = {}
var _invalid_error: NuxieError = null

static func null_value() -> NuxValue:
	return NuxValue.new()

static func bool_value(value: bool) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.BOOL
	out.bool_val = value
	return out

static func number(value: float) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.NUMBER
	out.number_val = value
	return out

static func string(value: String) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.STRING
	out.string_val = value
	return out

static func duration_ms(milliseconds: int) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.DURATION_MS
	out.milliseconds_val = milliseconds
	return out

static func moment_ms(milliseconds: int) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.MOMENT_MS
	out.milliseconds_val = milliseconds
	return out

static func list(items: Array) -> NuxValue:
	var out := NuxValue.new()
	out.kind = Kind.LIST
	for item in items:
		out.list_val.append(item if item is NuxValue else from_variant(item))
	return out

static func _validate_dictionary_keys(raw: Dictionary) -> NuxieError:
	var seen := {}
	for key in raw.keys():
		if not (key is String or key is StringName):
			return NuxieError.new("invalidValue", "NuxValue record keys must be String or StringName")
		var key_str := str(key)
		if seen.has(key_str):
			return NuxieError.new("invalidValue", "Duplicate record key after string conversion: " + key_str)
		seen[key_str] = true
	return null

static func record(fields: Dictionary) -> NuxValue:
	var key_err := _validate_dictionary_keys(fields)
	if key_err != null:
		return _invalid(key_err.message)
	var out := NuxValue.new()
	out.kind = Kind.RECORD
	for key in fields.keys():
		var value: Variant = fields[key]
		out.record_val[str(key)] = value if value is NuxValue else from_variant(value)
	return out

static func _invalid(message: String) -> NuxValue:
	var out := NuxValue.new()
	out._invalid_error = NuxieError.new("invalidValue", message)
	return out

static func from_variant(raw: Variant, depth: int = 0) -> NuxValue:
	if depth > MAX_DEPTH:
		return _invalid("NuxValue exceeds maximum nesting depth")
	if raw == null:
		return null_value()
	if raw is NuxValue:
		return raw
	if raw is bool:
		return bool_value(raw)
	if raw is int or raw is float:
		return number(float(raw))
	if raw is String or raw is StringName:
		return string(str(raw))
	if raw is Array:
		var mapped: Array = []
		for item in raw:
			mapped.append(from_variant(item, depth + 1))
		var out := NuxValue.new()
		out.kind = Kind.LIST
		out.list_val = mapped
		return out
	if raw is Dictionary:
		var key_err := _validate_dictionary_keys(raw)
		if key_err != null:
			return _invalid(key_err.message)
		var mapped := {}
		for key in raw.keys():
			mapped[str(key)] = from_variant(raw[key], depth + 1)
		var out := NuxValue.new()
		out.kind = Kind.RECORD
		out.record_val = mapped
		return out
	return _invalid("Unsupported NuxValue variant type")

static func validate_variant(raw: Variant, depth: int = 0) -> NuxieError:
	if depth > MAX_DEPTH:
		return NuxieError.new("invalidValue", "NuxValue exceeds maximum nesting depth")
	if raw == null or raw is bool or raw is int or raw is String or raw is StringName:
		return null
	if raw is NuxValue:
		return raw._validate(depth)
	if raw is float:
		if is_nan(raw) or is_inf(raw):
			return NuxieError.new("invalidValue", "NuxValue.number must be finite")
		return null
	if raw is Array:
		for item in raw:
			var err := validate_variant(item, depth + 1)
			if err != null:
				return err
		return null
	if raw is Dictionary:
		var key_err := _validate_dictionary_keys(raw)
		if key_err != null:
			return key_err
		for key in raw.keys():
			var err := validate_variant(raw[key], depth + 1)
			if err != null:
				return err
		return null
	return NuxieError.new("invalidValue", "Unsupported NuxValue variant type")

func _validate(depth: int = 0) -> NuxieError:
	if _invalid_error != null:
		return _invalid_error
	if depth > MAX_DEPTH:
		return NuxieError.new("invalidValue", "NuxValue exceeds maximum nesting depth")
	if kind == Kind.NUMBER and (is_nan(number_val) or is_inf(number_val)):
		return NuxieError.new("invalidValue", "NuxValue.number must be finite")
	if kind == Kind.LIST:
		for item in list_val:
			if not item is NuxValue:
				return NuxieError.new("invalidValue", "NuxValue.list items must be NuxValue")
			var err: NuxieError = item._validate(depth + 1)
			if err != null:
				return err
	if kind == Kind.RECORD:
		var key_err := _validate_dictionary_keys(record_val)
		if key_err != null:
			return key_err
		for key in record_val.keys():
			var item: Variant = record_val[key]
			if not item is NuxValue:
				return NuxieError.new("invalidValue", "NuxValue.record fields must be NuxValue")
			var err: NuxieError = item._validate(depth + 1)
			if err != null:
				return err
	return null

func to_tagged() -> Dictionary:
	match kind:
		Kind.NULL:
			return {"t": "null"}
		Kind.BOOL:
			return {"t": "bool", "v": bool_val}
		Kind.NUMBER:
			return {"t": "number", "v": number_val}
		Kind.STRING:
			return {"t": "string", "v": string_val}
		Kind.DURATION_MS:
			return {"t": "duration_ms", "v": str(milliseconds_val)}
		Kind.MOMENT_MS:
			return {"t": "moment_ms", "v": str(milliseconds_val)}
		Kind.LIST:
			var arr: Array = []
			for item in list_val:
				arr.append(item.to_tagged())
			return {"t": "list", "v": arr}
		Kind.RECORD:
			var obj := {}
			for key in record_val.keys():
				obj[str(key)] = record_val[key].to_tagged()
			return {"t": "record", "v": obj}
	return {"t": "null"}

static func from_tagged(raw: Variant, depth: int = 0) -> NuxValue:
	if depth > MAX_DEPTH or not raw is Dictionary:
		return null_value()
	var tag := str(raw.get("t", "null"))
	match tag:
		"null":
			return null_value()
		"bool":
			return bool_value(bool(raw.get("v", false)))
		"number":
			return number(float(raw.get("v", 0.0)))
		"string":
			return string(str(raw.get("v", "")))
		"duration_ms":
			var raw_dur: Variant = raw.get("v", 0)
			if raw_dur is String and raw_dur.is_valid_int():
				return duration_ms(raw_dur.to_int())
			return duration_ms(int(raw_dur))
		"moment_ms":
			var raw_mom: Variant = raw.get("v", 0)
			if raw_mom is String and raw_mom.is_valid_int():
				return moment_ms(raw_mom.to_int())
			return moment_ms(int(raw_mom))
		"list":
			var items: Array = []
			var raw_items: Variant = raw.get("v", [])
			if raw_items is Array:
				for item in raw_items:
					items.append(from_tagged(item, depth + 1))
			var out := NuxValue.new()
			out.kind = Kind.LIST
			out.list_val = items
			return out
		"record":
			var fields := {}
			var raw_fields: Variant = raw.get("v", {})
			if raw_fields is Dictionary:
				for key in raw_fields.keys():
					fields[str(key)] = from_tagged(raw_fields[key], depth + 1)
			var out := NuxValue.new()
			out.kind = Kind.RECORD
			out.record_val = fields
			return out
	return null_value()

static func encode_map(values: Dictionary) -> Dictionary:
	var out := {}
	for key in values.keys():
		var item: Variant = values[key]
		var val: NuxValue = item if item is NuxValue else from_variant(item)
		out[str(key)] = val.to_tagged()
	return out

static func decode_map(raw: Variant) -> Dictionary:
	var out := {}
	if raw is Dictionary:
		for key in raw.keys():
			out[str(key)] = from_tagged(raw[key])
	return out
