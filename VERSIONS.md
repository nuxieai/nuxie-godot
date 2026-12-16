# Version contract

The wrapper version is **0.11.0**. It aligns the Godot addon and native bridges with the `0.11.0` Sync native SDKs (`Nux` + `NuxMachine`) without legacy shims. Source and binary inputs are pinned in [NATIVE-PINS.json](NATIVE-PINS.json): Godot 4.7.2, iOS `7366c7cac09ba0b0cade666b357fb02a5bb356c0` and Android `bc7cadb0c93dc22c326ee4acdaa864326af1ca95`.

Gradle and Swift Package Manager read the canonical manifest. The packer includes that same manifest with SHA-256 checksums for the staged addon. Android's revision-qualified Maven coordinate is a package-local build of the pinned source, not a claim that this version exists on Maven Central.

See [qualification](docs/testing-and-validation.md) for measured engine, platform and runtime coverage. Git history preserves the retired API; this repository documents only the replacement.
