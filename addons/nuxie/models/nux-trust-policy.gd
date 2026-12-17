class_name NuxTrustPolicy
extends RefCounted

enum Kind { APP_BUNDLE, SIGNED, DEVELOPMENT, UNSIGNED_REMOTE_UNSAFE }

var kind: Kind = Kind.APP_BUNDLE
var public_keys: Array[NuxPublicKey] = []
var bundle_id: String = ""
var has_minimum_version: bool = false
var minimum_version: int = 1
var _invalid_minimum_version: bool = false
var enforce_expiration: bool = true
var clock_skew_tolerance_ms: int = 300000
var enforce_monotonic_version: bool = false
var watermark_storage_path: String = ""
var anti_rollback_trust_domain: String = ""
var allow_loopback_http: bool = true

static func app_bundle() -> NuxTrustPolicy:
	var policy := NuxTrustPolicy.new()
	policy.kind = Kind.APP_BUNDLE
	return policy

static func development(allow_loopback: bool = true) -> NuxTrustPolicy:
	var policy := NuxTrustPolicy.new()
	policy.kind = Kind.DEVELOPMENT
	policy.allow_loopback_http = allow_loopback
	return policy

static func unsigned_remote_unsafe() -> NuxTrustPolicy:
	var policy := NuxTrustPolicy.new()
	policy.kind = Kind.UNSIGNED_REMOTE_UNSAFE
	return policy

static func signed(
	keys: Array,
	target_bundle_id: String,
	min_version: Variant = null,
	enforce_exp: bool = true,
	clock_skew_ms: int = 300000,
	monotonic: bool = false,
	watermark_path: String = "",
	trust_domain: String = ""
) -> NuxTrustPolicy:
	var policy := NuxTrustPolicy.new()
	policy.kind = Kind.SIGNED
	for item in keys:
		if item is NuxPublicKey:
			policy.public_keys.append(item)
	policy.bundle_id = target_bundle_id
	if min_version != null:
		policy.has_minimum_version = true
		if min_version is int:
			policy.minimum_version = min_version
		else:
			policy._invalid_minimum_version = true
	policy.enforce_expiration = enforce_exp
	policy.clock_skew_tolerance_ms = clock_skew_ms
	policy.enforce_monotonic_version = monotonic
	policy.watermark_storage_path = watermark_path
	policy.anti_rollback_trust_domain = trust_domain
	return policy

func _validate() -> NuxieError:
	if kind != Kind.SIGNED:
		return null
	if public_keys.is_empty() or public_keys.size() > 16:
		return NuxieError.new("invalidTrustPolicy", "Signed trust policy requires between 1 and 16 pinned public keys")
	for entry in public_keys:
		if entry == null or entry.key.strip_edges().is_empty():
			return NuxieError.new("invalidPublicKey", "Pinned public key text must not be empty")
	if bundle_id.strip_edges().is_empty():
		return NuxieError.new("invalidTrustPolicy", "Signed trust policy requires a non-empty bundle_id")
	if has_minimum_version and (_invalid_minimum_version or minimum_version < 1):
		return NuxieError.new("invalidTrustPolicy", "minimum_version must be an integer >= 1")
	if clock_skew_tolerance_ms < 0:
		return NuxieError.new("invalidTrustPolicy", "clock_skew_tolerance_ms must be >= 0")
	return null

func _to_wire() -> Dictionary:
	match kind:
		Kind.APP_BUNDLE:
			return {"kind": "app_bundle"}
		Kind.DEVELOPMENT:
			return {"kind": "development", "allowLoopbackHttp": allow_loopback_http}
		Kind.UNSIGNED_REMOTE_UNSAFE:
			return {"kind": "unsigned_remote_unsafe"}
		Kind.SIGNED:
			var keys_wire: Array = []
			for entry in public_keys:
				keys_wire.append(entry._to_wire())
			var out := {
				"kind": "signed",
				"publicKeys": keys_wire,
				"bundleId": bundle_id,
				"enforceExpiration": enforce_expiration,
				"clockSkewToleranceMs": clock_skew_tolerance_ms,
				"enforceMonotonicVersion": enforce_monotonic_version,
			}
			if has_minimum_version:
				out["minimumVersion"] = minimum_version
			if not watermark_storage_path.is_empty():
				out["watermarkStoragePath"] = NuxSource._resolve_native_path(watermark_storage_path)
			if not anti_rollback_trust_domain.is_empty():
				out["antiRollbackTrustDomain"] = anti_rollback_trust_domain
			return out
	return {"kind": "app_bundle"}
