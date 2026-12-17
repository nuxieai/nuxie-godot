class_name NuxConfiguration
extends RefCounted

enum PresentationMode { AUTOMATIC, INLINE_ONLY, NATIVE_MODALS }
enum ColorSchemeMode { SYSTEM, LIGHT, DARK }

var resources: Dictionary = {}
var start_event: String = ""
var start_arguments: Dictionary = {}
var presentation_mode: PresentationMode = PresentationMode.AUTOMATIC
var color_scheme: ColorSchemeMode = ColorSchemeMode.SYSTEM
var persistence_path: String = ""
var use_default_app_adapter: bool = true
var store: NuxStoreConfig = NuxStoreConfig.native_default()
## Map of NuxExternKey (or String extern name) -> Callable(call: NuxExternCall) -> NuxCallResult
var send_handlers: Dictionary = {}
var source_handlers: Dictionary = {}
var on_outcome: Callable = Callable()

func add_send_handler(key: NuxExternKey, handler: Callable) -> NuxConfiguration:
	send_handlers[key] = handler
	return self

func add_source_handler(key: NuxExternKey, handler: Callable) -> NuxConfiguration:
	source_handlers[key] = handler
	return self
