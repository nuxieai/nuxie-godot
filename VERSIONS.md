# Version contract

The wrapper version is **0.15.0**. It aligns the Godot addon and native bridges with the `0.15.0` Sync native SDKs (`Nux` + `NuxMachine`) and shared `NuxStandaloneBridgeCore` without legacy shims. Source and binary inputs are pinned in [NATIVE-PINS.json](NATIVE-PINS.json) (schema v2): Godot 4.7.2, iOS `e66aa593a13edb5033c68f7c0112d588ac16ce79` (`0.15.0`) and Android `e8edf8b787b6bdf921ddc78054feffdd58da9a65` (`0.15.0`).

Gradle and Swift Package Manager read the canonical manifest. The packer includes that same manifest with SHA-256 checksums for the staged addon. Android's revision-qualified Maven coordinate is a package-local build of the pinned source, not a claim that this version exists on Maven Central.

See [qualification](docs/testing-and-validation.md) for measured engine, platform and runtime coverage. Git history preserves the retired API; this repository documents only the replacement.
