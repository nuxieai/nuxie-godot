# Version contract

The wrapper version is **0.13.0**. It aligns the Godot addon and native bridges with the `0.13.0` Sync native SDKs (`Nux` + `NuxMachine`) and shared `NuxStandaloneBridgeCore` without legacy shims. Source and binary inputs are pinned in [NATIVE-PINS.json](NATIVE-PINS.json) (schema v2): Godot 4.7.2, iOS `0617d83b8e8e8c7eac2095e1a2da0c2b13d4db2a` (`0.13.0`) and Android `da04c2d15ba0881372da40c0200cc5176ecd219a` (`0.13.0`).

Gradle and Swift Package Manager read the canonical manifest. The packer includes that same manifest with SHA-256 checksums for the staged addon. Android's revision-qualified Maven coordinate is a package-local build of the pinned source, not a claim that this version exists on Maven Central.

See [qualification](docs/testing-and-validation.md) for measured engine, platform and runtime coverage. Git history preserves the retired API; this repository documents only the replacement.
