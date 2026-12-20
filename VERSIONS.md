# Version contract

The wrapper version is **0.12.0**. It aligns the Godot addon and native bridges with the `0.12.1` Sync native SDKs (`Nux` + `NuxMachine`) and shared `NuxStandaloneBridgeCore` without legacy shims. Source and binary inputs are pinned in [NATIVE-PINS.json](NATIVE-PINS.json) (schema v2): Godot 4.7.2, iOS `b6e532c41977edf1a4d42c00f0e7a7d45cd3331a` (`0.12.1`) and Android `de6bff17afc952dca9931b2647a0657aa87f5807` (`0.12.1`).

Gradle and Swift Package Manager read the canonical manifest. The packer includes that same manifest with SHA-256 checksums for the staged addon. Android's revision-qualified Maven coordinate is a package-local build of the pinned source, not a claim that this version exists on Maven Central.

See [qualification](docs/testing-and-validation.md) for measured engine, platform and runtime coverage. Git history preserves the retired API; this repository documents only the replacement.
