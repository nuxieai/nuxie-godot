class_name NuxPresentationHandle
extends RefCounted

signal finished(outcome: NuxOutcome)

var session_id: String
var outcome: NuxOutcome
var _update_resources_fn: Callable
var _set_color_scheme_fn: Callable
var _update_handlers_fn: Callable
var _dismiss_fn: Callable

func _init(
	in_session_id: String,
	update_resources_fn: Callable,
	set_color_scheme_fn: Callable,
	update_handlers_fn: Callable,
	dismiss_fn: Callable
) -> void:
	session_id = in_session_id
	_update_resources_fn = update_resources_fn
	_set_color_scheme_fn = set_color_scheme_fn
	_update_handlers_fn = update_handlers_fn
	_dismiss_fn = dismiss_fn

func wait_for_outcome() -> NuxOutcome:
	if outcome != null:
		return outcome
	return await finished

func update_resources(resources: Dictionary) -> NuxieResult:
	if outcome != null or resources.is_empty():
		return NuxieResult.new()
	return await _update_resources_fn.call(resources)

func set_resource(resource_name: String, value: Variant) -> NuxieResult:
	return await update_resources({resource_name: value})

func set_color_scheme(color_scheme: NuxConfiguration.ColorSchemeMode) -> NuxieResult:
	if outcome != null:
		return NuxieResult.new()
	return await _set_color_scheme_fn.call(color_scheme)

func update_handlers(
	send_handlers: Variant = null,
	source_handlers: Variant = null,
	use_default_app_adapter: Variant = null,
	store_config: NuxStoreConfig = null
) -> NuxieResult:
	if outcome != null:
		return NuxieResult.new()
	return await _update_handlers_fn.call(send_handlers, source_handlers, use_default_app_adapter, store_config)

func dismiss(reason: String = "") -> NuxieResult:
	if outcome != null:
		return NuxieResult.new()
	return await _dismiss_fn.call(reason)

var _finished_emitted: bool = false

func _settle(terminal: NuxOutcome) -> void:
	if outcome != null:
		return
	outcome = terminal
	_emit_finished(terminal)

func _emit_finished(terminal: NuxOutcome) -> void:
	if _finished_emitted:
		return
	_finished_emitted = true
	_update_resources_fn = Callable()
	_set_color_scheme_fn = Callable()
	_update_handlers_fn = Callable()
	_dismiss_fn = Callable()
	finished.emit(terminal)
