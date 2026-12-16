# Changelog

## [0.11.0]

- Resets wrapper version to `0.11.0` and pins `nuxie-ios` (`7366c7cac09ba0b0cade666b357fb02a5bb356c0`) and `nuxie-android` (`bc7cadb0c93dc22c326ee4acdaa864326af1ca95`).
- Cuts Bazel native artifact verification and preparation over from `NuxieRuntime`/`NUXIE_RUNTIME_USE_LOCAL` to `Nux` + `NuxMachine` and `NUX_RUNTIME_USE_LOCAL=0` / `NUX_MACHINE_USE_LOCAL=0`.
- Aligns the iOS, Android, and GDScript bridges with the `0.11.0` Sync SDK API (`FeatureAccess` with `is_metered`/`ends_at_ms`/`stale_at_ms`, `hasFeature(requiredBalance, refresh)`, `spendFeature(amount, operation)` / `SpendResult`, `refreshFeatures()`, `navigate(url)`, `experiencesEnabled`, async `reset()`, `shutdownAndAwait()`, nullable iOS `StoreProduct.placementId`, and removal of retired `setLocaleIdentifier`, `consumeFeature`, `NuxieActivityInfo`, and `ExperienceRef.journeyId`).

## 1.0.0

First public stable release of the Nuxie Godot SDK for iOS and Android.
