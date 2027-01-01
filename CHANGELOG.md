# Changelog

## 0.18.0

- Updates the Godot wrapper to `0.18.0` and pins `nuxie-ios` `0.18.0` (`793ca4daec7762de51340d12e3a9f39d74137728`) and `nuxie-android` `0.18.0` (`b754d0be31d749d138027f51931a482930e5432e`) with embedded `nux` `0.20.0` (`nux-apple-v0.20.0` / `nux-android-v0.20.0`, `26d4eb69370589345adfd748b0766772d41bbe01`).
- Inherits native `0.18.0` runtime updates: TalkBack semantic accessibility for engine-drawn Android Experiences, live-synthesized Luau audio (`Audio.start(...)`) on Android via AAudio/AudioTrack, Wave A `passiveStoreSync` coexistence & Wave E sync migration directives, and `nux` `0.20.0` rendering/Primer improvements (direct-to-screen leading shaders, static leaf box filter & shader caches, Primer-native instance overrides, preview route jump, and native `appId` verification on identity-bound v1 manifests).

## 0.17.0

- Updates the Godot wrapper to `0.17.0` and pins `nuxie-ios` `0.17.0` (`a1f1b651e87fc5359ae095d2613b06e14ead2bc4`) and `nuxie-android` `0.17.0` (`691dc594c63e2cdbc14d55647574a49a57aea374`) with embedded `nux` `0.19.0` (`nux-apple-v0.19.0` / `nux-android-v0.19.0`, `ff814b3301eff225168321ec459d9e501bcb3a19`, `PRMP` v44 / wire v8 floor).
- **Breaking standalone bundle format change (`PRMP` v37 → v44, wire v7 → v8):** Native `0.17.0` SDKs enforce a strict `PRMP` v44 / wire v8 floor (`nux v0.19.0`, adding named slots & `has_slot`, `match` variant destructuring, resource `retry`, `append` list mutations, and anchored overlays & declarative focus); rebuild standalone `.nux` bundles with a `0.19.0+` `nux` compiler, re-sign signed bundles, and increment bundle `version` when anti-rollback protection is enabled.
- Inherits native `0.17.0` runtime updates: Wave 6B anchored overlay hit-test yielding / declarative focus & blur plumbing, native presentation settlement (`nux_machine_presentation_settled`), iOS store ownership recovery fix, and Android custom-data SQLite resilience fixes.

## 0.16.0

- Updates the Godot wrapper to `0.16.0` and pins `nuxie-ios` `0.16.0` (`2f59535ac2a631735a2bf490333f3da97afb5c7b`) and `nuxie-android` `0.16.0` (`69c6ac7827a9de7d72d0bd338c002b9dc53fd981`) with embedded `nux` `0.18.0` (`nux-apple-v0.18.0` / `nux-android-v0.18.0`, `f8ddd659a0dbf21eb2e18356ce8a972ceed98eec`, `PRMP` v37 / wire v7 floor).
- **Breaking standalone bundle format change (`PRMP` v36 → v37, wire v7):** Native `0.16.0` SDKs enforce a strict `PRMP` v37 floor (`nux v0.18.0`); rebuild standalone `.nux` bundles with a `0.18.0+` `nux` compiler, re-sign signed bundles, and increment bundle `version` when anti-rollback protection is enabled.
- Inherits native `0.16.0` (including `0.15.1`) runtime updates: preview `Show` live-swap timing and UIKit modal teardown serialization fixes, SDK custom data (`sdk_public_read`, `GET /v1/custom-data`) and in-memory signed customer identity proof runtime support, plus iOS Scene3d/Luau audio routing and component artboard materialization improvements.
- Includes CI and build improvements: validated native SDK bundle reuse across protected CI and release jobs, parallel Android/iOS preparation before dual packaging, and precise variant/producer-lock validation.

## 0.15.0

- Updates the Godot wrapper to `0.15.0` and pins `nuxie-ios` `0.15.0` (`e66aa593a13edb5033c68f7c0112d588ac16ce79`) and `nuxie-android` `0.15.0` (`e8edf8b787b6bdf921ddc78054feffdd58da9a65`) with embedded `nux` `0.17.0` (`nux-apple-v0.17.0` / `nux-android-v0.17.0`, `a9f419961e97c3181dd49ce5e6e725c03d7400d9`, C-API ABI v5, `PRMP` v36).
- Inherits native `0.15.0` updates: Host-App QR preview links with build gating and URL scheme discovery, retirement of `NuxieRuntimeMode.staging` and the `pk_draft` staging namespace, and Android API 23–25 dialog navigation bar scrim handling.
- Adapts the iOS and Android Godot bridges (`handleDeepLink`, `handleIntent`, and `redeemWebClaimUrl`) to native `0.15.0`'s `NuxieDeepLinkResult` return type and `Nuxie.redeemWebClaim(uri, claimQueryParameter)` so web claim redemption stays isolated from preview links while preserving the Godot `NuxieWebClaimResult` contract.

## 0.14.0

- Updates the Godot wrapper to `0.14.0` and pins `nuxie-ios` `0.14.0` (`12540acde66275422ecb6579f76e158bf3fa1143`) and `nuxie-android` `0.14.0` (`820f6f6f3c6879dcaff7d1753b6d79324a79ec87`) with embedded `nux` `0.17.0` (`nux-apple-v0.17.0` / `nux-android-v0.17.0`, `a9f419961e97c3181dd49ce5e6e725c03d7400d9`, C-API ABI v5, zero legacy `.riv` runtime code, `PRMP` v36).
- **Breaking standalone bundle format change (`PRMP` v35 → v36):** Native `0.14.0` SDKs enforce a strict `PRMP` v36 floor; rebuild standalone `.nux` bundles with a `0.17.0+` `nux` compiler, re-sign signed bundles, and increment bundle `version` when anti-rollback protection is enabled.
- Inherits native `0.14.0` runtime updates: Primer root `status-bar` and `home-bar` appearance wiring on iOS and Android, `pk_draft` staging key support, and W25 `PreviewSession` redemption.

## 0.13.0

- Updates the Godot wrapper to `0.13.0` and pins `nuxie-ios` `0.13.0` (`0617d83b8e8e8c7eac2095e1a2da0c2b13d4db2a`) and `nuxie-android` `0.13.0` (`da04c2d15ba0881372da40c0200cc5176ecd219a`) with embedded `nux` `0.16.0` (`PRMP` v35).
- Links `CoreHaptics.framework` in `addons/nuxie/ios/nuxie_godot.gdip` for native Core Haptics playback alongside Android `Vibrator` haptics.
- **Breaking standalone bundle format change (`PRMP` v30 → v35):** Native `0.13.0` SDKs enforce a strict `PRMP` v35 floor; rebuild standalone `.nux` bundles with a `0.16.0+` `nux` compiler, re-sign signed bundles, and increment bundle `version` when anti-rollback protection is enabled.

## [0.12.0]

- Upgrades `NATIVE-PINS.json` to canonical schema v2 (`0.12.0`) pinning `nuxie-ios` (`d1899937186b4b0d58c6814440e7bcc92d863854`, `0.12.0`) and `nuxie-android` (`7365977f6d060f74150edada867d5fd14ce03025`, `0.12.0`).
- Migrates the iOS and Android standalone Nux bridges (`NuxStandaloneBridge.swift` and `NuxStandaloneBridge.kt`) onto the shared `NuxStandaloneBridgeCore` and `NuxBridgeWire` implementations while preserving Godot's pass-through overlay window, `handlerGeneration` tracking, lossless 64-bit temporal string encoding, and checkpoint-preserving detach teardown.
- Replaces legacy web checkout breakout APIs with generic Web Surface Sessions (`NuxieWebSessionRequest`, `NuxieWebSession`, `NuxieWebSessionStatus`, `prepare_web_session`, `open_web_session`, `get_web_session_status`, `reconcile_pending_web_session`, `redeem_web_claim_url`, `redeem_web_claim_token`, `web_claim_failed`).
- Adds `Nuxie.diagnose() -> Dictionary` for synchronous runtime diagnostics (`sdk_version`, `status`, `configured`, `distinct_id`, `feature_count`, `platform`, `hints`).
- Adds cross-wrapper wire conformance tests covering `nux-bridge-conformance.json` vectors across iOS, Android, and GDScript.

## [0.11.0]

- Resets wrapper version to `0.11.0` and pins `nuxie-ios` (`7366c7cac09ba0b0cade666b357fb02a5bb356c0`) and `nuxie-android` (`bc7cadb0c93dc22c326ee4acdaa864326af1ca95`).
- Cuts Bazel native artifact verification and preparation over from `NuxieRuntime`/`NUXIE_RUNTIME_USE_LOCAL` to `Nux` + `NuxMachine` and `NUX_RUNTIME_USE_LOCAL=0` / `NUX_MACHINE_USE_LOCAL=0`.
- Aligns the iOS, Android, and GDScript bridges with the `0.11.0` Sync SDK API (`FeatureAccess` with `is_metered`/`ends_at_ms`/`stale_at_ms`, `hasFeature(requiredBalance, refresh)`, `spendFeature(amount, operation)` / `SpendResult`, `refreshFeatures()`, `navigate(url)`, `experiencesEnabled`, async `reset()`, `shutdownAndAwait()`, nullable iOS `StoreProduct.placementId`, and removal of retired `setLocaleIdentifier`, `consumeFeature`, `NuxieActivityInfo`, and `ExperienceRef.journeyId`).

## 1.0.0

First public stable release of the Nuxie Godot SDK for iOS and Android.
