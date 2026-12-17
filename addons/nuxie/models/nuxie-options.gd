class_name NuxieOptions
extends Resource

enum EnvironmentKind { PRODUCTION, DEVELOPMENT }
enum LogLevel { WARNING, DEBUG, INFO, ERROR, NONE, VERBOSE }
enum WebCheckoutRouting { EXPERIENCE_CONTROLLED, PREFER_WEB_BREAKOUT }

@export var ios_api_key: String = ""
@export var android_api_key: String = ""
@export var environment: EnvironmentKind = EnvironmentKind.PRODUCTION
@export var log_level: LogLevel = LogLevel.WARNING
@export var experiences_enabled: bool = true
@export var web_checkout_routing: WebCheckoutRouting = WebCheckoutRouting.EXPERIENCE_CONTROLLED
var billing: NuxieBilling = NuxieBilling.new()
