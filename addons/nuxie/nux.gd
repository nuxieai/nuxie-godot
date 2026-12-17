class_name Nux
extends RefCounted
## Zero-cloud standalone Nux + Primer entry point for Godot.
## Does not require Nuxie.configure(), a Nuxie API key, or a Nuxie cloud account.

static var _test_client: Node = null

static func _set_client_for_tests(client: Node) -> void:
	_test_client = client

static func _resolve_client() -> Node:
	if _test_client != null and is_instance_valid(_test_client):
		return _test_client
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		return loop.root.get_node_or_null("Nuxie")
	return null

static func preload_bundle(source: NuxSource) -> NuxieResult:
	var client := _resolve_client()
	if client == null:
		return NuxieResult.new(NuxieError.new("unsupportedPlatform", "Enable the Nuxie Godot plugin to run standalone Nux"))
	return await client.nux_preload(source)

static func present(source: NuxSource, configuration: NuxConfiguration = null) -> NuxPresentResult:
	var client := _resolve_client()
	if client == null:
		return NuxPresentResult.new(null, NuxieError.new("unsupportedPlatform", "Enable the Nuxie Godot plugin to run standalone Nux"))
	return await client.nux_present(source, configuration)
