class_name NuxStoreConfig
extends RefCounted

enum Mode { DEFAULT, DISABLED, CUSTOM }

var mode: Mode = Mode.DEFAULT
var delegate: NuxStoreDelegate

static func native_default() -> NuxStoreConfig:
	var cfg := NuxStoreConfig.new()
	cfg.mode = Mode.DEFAULT
	return cfg

static func disabled() -> NuxStoreConfig:
	var cfg := NuxStoreConfig.new()
	cfg.mode = Mode.DISABLED
	return cfg

static func custom(store_delegate: NuxStoreDelegate) -> NuxStoreConfig:
	var cfg := NuxStoreConfig.new()
	cfg.mode = Mode.CUSTOM
	cfg.delegate = store_delegate
	return cfg

func _wire_mode() -> String:
	return ["default", "disabled", "custom"][mode]
