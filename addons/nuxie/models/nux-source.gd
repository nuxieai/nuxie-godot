class_name NuxSource
extends RefCounted

enum Kind { APP_BUNDLE, DIRECTORY, ARCHIVE, REMOTE }
enum CachePolicy { CACHE_FIRST_THEN_REFRESH, NETWORK_FIRST_WITH_FALLBACK, CACHE_ONLY }

var kind: Kind = Kind.APP_BUNDLE
var location: String = ""
var trust: NuxTrustPolicy
var cache_policy: CachePolicy = CachePolicy.CACHE_FIRST_THEN_REFRESH

static func app_bundle(bundle_name: String) -> NuxSource:
	var source := NuxSource.new()
	source.kind = Kind.APP_BUNDLE
	source.location = bundle_name
	source.trust = NuxTrustPolicy.app_bundle()
	return source

static func directory(path: String, trust_policy: NuxTrustPolicy = null) -> NuxSource:
	var source := NuxSource.new()
	source.kind = Kind.DIRECTORY
	source.location = path
	source.trust = trust_policy if trust_policy != null else NuxTrustPolicy.development()
	return source

static func archive(path: String, trust_policy: NuxTrustPolicy) -> NuxSource:
	var source := NuxSource.new()
	source.kind = Kind.ARCHIVE
	source.location = path
	source.trust = trust_policy
	return source

static func remote(url: String, trust_policy: NuxTrustPolicy, cache: CachePolicy = CachePolicy.CACHE_FIRST_THEN_REFRESH) -> NuxSource:
	var source := NuxSource.new()
	source.kind = Kind.REMOTE
	source.location = url
	source.trust = trust_policy
	source.cache_policy = cache
	return source

func _validate() -> NuxieError:
	var trimmed := location.strip_edges()
	if trimmed.is_empty():
		return NuxieError.new("invalidArgument", "NuxSource location must not be empty")
	if trust == null:
		return NuxieError.new("invalidTrustPolicy", "NuxSource requires a trust policy")
	if kind == Kind.APP_BUNDLE and trust.kind != NuxTrustPolicy.Kind.APP_BUNDLE:
		return NuxieError.new("invalidTrustPolicy", "AppBundle NuxSource only supports NuxTrustPolicy.app_bundle()")
	var trust_err := trust._validate()
	if trust_err != null:
		return trust_err
	if kind == Kind.REMOTE:
		var lower := trimmed.to_lower()
		if not lower.begins_with("https://") and not lower.begins_with("http://"):
			return NuxieError.new("invalidURL", "Remote NuxSource URL must use http or https")
	return null

static func _resolve_native_path(raw: String) -> String:
	var trimmed := raw.strip_edges()
	if trimmed.begins_with("user://"):
		return ProjectSettings.globalize_path(trimmed)
	return trimmed

func _to_wire() -> Dictionary:
	var trimmed := location.strip_edges()
	match kind:
		Kind.APP_BUNDLE:
			return {"kind": "app_bundle", "name": trimmed, "trust": trust._to_wire()}
		Kind.DIRECTORY:
			return {"kind": "directory", "path": _resolve_native_path(trimmed), "trust": trust._to_wire()}
		Kind.ARCHIVE:
			return {"kind": "archive", "path": _resolve_native_path(trimmed), "trust": trust._to_wire()}
		Kind.REMOTE:
			var cache_wire := "cache_first_then_refresh"
			if cache_policy == CachePolicy.NETWORK_FIRST_WITH_FALLBACK:
				cache_wire = "network_first_with_fallback"
			elif cache_policy == CachePolicy.CACHE_ONLY:
				cache_wire = "cache_only"
			return {"kind": "remote", "url": trimmed, "trust": trust._to_wire(), "cachePolicy": cache_wire}
	return {}
