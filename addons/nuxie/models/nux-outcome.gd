class_name NuxOutcome
extends RefCounted

enum Kind { EXITED, DISMISSED, FAILED }

var kind: Kind = Kind.EXITED
var reason: String = ""
var error_code: String = ""
var error_message: String = ""

static func exited() -> NuxOutcome:
	var out := NuxOutcome.new()
	out.kind = Kind.EXITED
	return out

static func dismissed(dismiss_reason: String = "") -> NuxOutcome:
	var out := NuxOutcome.new()
	out.kind = Kind.DISMISSED
	out.reason = dismiss_reason
	return out

static func failed(code: String, message: String) -> NuxOutcome:
	var out := NuxOutcome.new()
	out.kind = Kind.FAILED
	out.error_code = code if not code.is_empty() else "error"
	out.error_message = message if not message.is_empty() else "Standalone Nux execution failed"
	return out
