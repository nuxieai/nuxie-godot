#!/usr/bin/env python3
"""Verify native producers' sdk-artifacts.json and describe Bazel imports.

This consumes the native SDK preparation contract. It does not create a second
receipt: the original manifest remains the provenance and packaging boundary.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import shutil
import sys
import xml.etree.ElementTree as ET


def relative(value):
    if not isinstance(value, str) or any(character in value for character in "\0\r\n\\"):
        raise ValueError("Artifact paths must be relative POSIX paths on one line")
    path = PurePosixPath(value)
    if path.is_absolute() or ".." in path.parts or path.as_posix() != value or value in {"", "."}:
        raise ValueError("Unsafe artifact path: " + value)
    return value


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def inventory(manifest_path, sdk, expected_revision):
    root = manifest_path.parent.resolve()
    receipt = json.loads(manifest_path.read_text())
    if receipt.get("schemaVersion") != 1 or receipt.get("sdk") != sdk:
        raise ValueError("Expected schemaVersion 1 " + sdk + " sdk-artifacts.json")
    if not re.fullmatch(r"[0-9a-f]{40}", expected_revision) or receipt.get("sourceRevision") != expected_revision:
        raise ValueError("Prepared SDK sourceRevision must equal NATIVE-PINS.json: " + expected_revision)
    if receipt.get("sourceDirty") is not False:
        raise ValueError("Downstream imports require native artifacts from committed source")
    files = {}
    for item in receipt.get("artifacts", []):
        name = relative(item["path"])
        if name in files or name == "sdk-artifacts.json":
            raise ValueError("Duplicate or reserved artifact path: " + name)
        path = root / name
        if path.is_symlink() or not path.is_file() or not path.resolve().is_relative_to(root):
            raise ValueError("Missing or unsafe artifact: " + name)
        if not isinstance(item.get("size"), int) or item["size"] != path.stat().st_size:
            raise ValueError("Artifact size changed: " + name)
        if not re.fullmatch(r"[0-9a-f]{64}", item.get("sha256", "")) or sha256(path) != item["sha256"]:
            raise ValueError("Artifact SHA-256 changed: " + name)
        files[name] = item
    if not files:
        raise ValueError("The SDK manifest must inventory its prepared products")
    links = {}
    for item in receipt.get("symlinks", []):
        name = relative(item["path"])
        target = item["target"]
        if name in files or name in links or not isinstance(target, str) or os.path.isabs(target):
            raise ValueError("Duplicate or unsafe artifact symlink: " + name)
        path = root / name
        try:
            destination = path.resolve(strict=True)
        except (OSError, RuntimeError) as error:
            raise ValueError("Broken artifact symlink: " + name) from error
        if not path.is_symlink() or os.readlink(path) != target or not destination.is_relative_to(root):
            raise ValueError("Artifact symlink changed or escapes its products: " + name)
        resolved = destination.relative_to(root).as_posix()
        if resolved not in files and not any(file.startswith(resolved + "/") for file in files):
            raise ValueError("Artifact symlink refers to unverified content: " + name)
        links[name] = target
    return receipt, root, files, links


def copy_verified_file(root, value, destination, files):
    """Publish one receipt-listed file and recheck the copied bytes."""
    name = relative(value)
    if name not in files:
        raise ValueError("Cannot publish an uninventoried artifact: " + name)
    destination = Path(destination)
    if destination.is_symlink():
        raise ValueError("Preserving publication symlink: " + str(destination))
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(Path(root) / name, destination)
    item = files[name]
    if destination.stat().st_size != item["size"] or sha256(destination) != item["sha256"]:
        raise ValueError("Artifact changed during publication: " + name)


def copy_verified_tree(root, value, destination, files, links):
    """Copy only the receipt's files and internal symlinks for one product tree."""
    name = relative(value)
    source = Path(root) / name
    destination = Path(destination)
    prefix = name + "/"
    selected = sorted(file for file in files if file.startswith(prefix))
    if not selected:
        raise ValueError("Cannot publish an empty or uninventoried artifact directory: " + name)
    if destination.is_symlink():
        raise ValueError("Preserving publication symlink: " + str(destination))
    selected_links = {path: target for path, target in links.items() if path.startswith(prefix)}
    for path in selected_links:
        if not (Path(root) / path).resolve(strict=True).is_relative_to(source.resolve()):
            raise ValueError("Artifact symlink leaves its published product tree: " + path)
    for path in selected:
        copy_verified_file(root, path, destination / Path(path).relative_to(name), files)
    for path, target in selected_links.items():
        output = destination / Path(path).relative_to(name)
        output.parent.mkdir(parents=True, exist_ok=True)
        if output.is_symlink() and os.readlink(output) == target:
            continue
        output.symlink_to(target)


def rule(kind, **attrs):
    return kind + "(\n" + "".join("    " + key + " = " + repr(value) + ",\n" for key, value in attrs.items()) + ")\n"


def file_reference(value, files):
    name = relative(value)
    if name not in files:
        raise ValueError("Product refers to an uninventoried artifact: " + name)
    return "artifacts/" + name


def directory_references(value, files):
    name = relative(value)
    matches = ["artifacts/" + file for file in files if file.startswith(name + "/")]
    if not matches:
        raise ValueError("Product refers to an empty or uninventoried directory: " + name)
    return sorted(matches)


def match_xcframework_slice(info, xcframework_path, platform, architectures, native, files):
    file_reference(native["library"], files)
    file_reference(native["moduleMap"], files)
    headers = directory_references(native["headers"], files)
    candidates = [item for item in info["AvailableLibraries"]
                  if item["SupportedPlatform"] == ("macos" if platform == "macos" else "ios")
                  and item.get("SupportedPlatformVariant", "") == ("simulator" if platform == "ios-simulator" else "")
                  and set(architectures).issubset(item["SupportedArchitectures"])]
    if len(candidates) != 1:
        raise ValueError("The pinned " + native["module"] + " XCFramework does not contain one matching platform slice")
    selected = candidates[0]
    slice_root = xcframework_path + "/" + selected["LibraryIdentifier"]
    if native["library"] != slice_root + "/" + selected["LibraryPath"] or native["headers"] != slice_root + "/" + selected["HeadersPath"]:
        raise ValueError("Product native dependencies do not match the " + native["module"] + " XCFramework slice")
    valid_module_maps = {
        native["headers"] + "/module.modulemap",
        native["headers"] + "/" + native["module"] + "/module.modulemap",
    }
    if native["moduleMap"] not in valid_module_maps:
        raise ValueError("Unexpected module map path for " + native["module"])
    return headers


def ios_build(receipt, root, files):
    runtime = receipt["runtime"]
    runtime_path = relative(runtime["path"])
    if not re.fullmatch(r"[0-9a-f]{64}", runtime.get("checksum", "")) or not re.fullmatch(r"[0-9a-f]{40}", runtime.get("sourceCommit", "")):
        raise ValueError("Prepared iOS SDK must identify its checksum-pinned runtime")
    info = plistlib.loads((root / runtime_path / "Info.plist").read_bytes())
    file_reference(runtime_path + "/Info.plist", files)
    native_frameworks = set()
    machine_path = None
    machine_info = None
    machine_frameworks = set()
    lines = [
        'load("@rules_apple//apple:apple.bzl", "apple_dynamic_framework_import", "apple_static_xcframework_import")\n',
        'load("@rules_apple//apple:resources.bzl", "apple_bundle_import", "apple_resource_group")\n',
        'load("@rules_cc//cc:cc_library.bzl", "cc_library")\n',
        'load("@rules_swift//swift:swift.bzl", "swift_import")\n',
        'package(default_visibility = ["//visibility:public"])\n',
    ]
    selections = {"sdk": {}, "nux": {}, "framework": {}, "resources": {}}
    identities = set()
    for product in receipt["products"]:
        platform, configuration = product["platform"], product["configuration"]
        if platform not in {"ios-device", "ios-simulator", "macos"} or configuration not in {"Debug", "Release"}:
            raise ValueError("Unsupported prepared iOS platform or configuration")
        if product["module"] != "Nuxie" or product["swiftDependencies"] not in (["NuxEngine", "Nux"], ["NuxEngine", "Nux", "NuxMachine"]):
            raise ValueError("Unexpected prepared SDK Swift module dependencies")
        has_machine = "NuxMachine" in product["swiftDependencies"]
        if platform == "macos" and has_machine:
            raise ValueError("macOS products must not link NuxMachine")
        architectures = product["architectures"]
        if not architectures or len(architectures) != len(set(architectures)) or set(architectures) - {"arm64", "x86_64"}:
            raise ValueError("Unsupported or duplicate prepared iOS architectures")
        if platform == "ios-device" and architectures != ["arm64"]:
            raise ValueError("iOS device products must contain arm64")
        prefix = platform.replace("-", "_") + "_" + configuration.lower()
        framework_files = directory_references(product["framework"], files)
        bundles = product["resourceBundles"]
        if [PurePosixPath(b).name for b in bundles] != ["Nuxie_Nuxie.bundle", "Nuxie_NuxEngine.bundle"]:
            raise ValueError("An iOS product must carry Nuxie_Nuxie.bundle and Nuxie_NuxEngine.bundle")
        lines.append(rule("apple_bundle_import", name=prefix + "_sdk_resources", bundle_imports=directory_references(bundles[0], files)))
        lines.append(rule("apple_bundle_import", name=prefix + "_engine_resources", bundle_imports=directory_references(bundles[1], files)))
        lines.append(rule("apple_resource_group", name=prefix + "_resources", resources=[":" + prefix + "_sdk_resources", ":" + prefix + "_engine_resources"]))
        expected_native = ["NuxC", "NuxMachineC"] if has_machine else ["NuxC"]
        actual_native = [item["module"] for item in product["nativeDependencies"]]
        if actual_native != expected_native:
            raise ValueError("Expected pinned " + ", ".join(expected_native) + " native dependencies")
        native_by_module = {item["module"]: item for item in product["nativeDependencies"]}
        nux_native = native_by_module["NuxC"]
        native_frameworks.update(nux_native["sdkFrameworks"])
        headers = match_xcframework_slice(info, runtime_path, platform, architectures, nux_native, files)
        lines.append(rule("cc_library", name=prefix + "_native_headers", hdrs=headers, includes=["artifacts/" + nux_native["headers"]]))
        machine_architectures = []
        if has_machine:
            machine_native = native_by_module["NuxMachineC"]
            expected_machine_path = "runtime/NuxMachine.xcframework"
            if not relative(machine_native["library"]).startswith(expected_machine_path + "/"):
                raise ValueError("NuxMachineC library must reside inside runtime/NuxMachine.xcframework")
            if machine_path is None:
                machine_path = expected_machine_path
                file_reference(machine_path + "/Info.plist", files)
                machine_info = plistlib.loads((root / machine_path / "Info.plist").read_bytes())
            machine_architectures = machine_native.get("architectures", list(architectures))
            if (not machine_architectures or len(machine_architectures) != len(set(machine_architectures))
                    or not set(machine_architectures).issubset(architectures)):
                raise ValueError("Unsupported or duplicate prepared NuxMachine architectures")
            machine_frameworks.update(machine_native["sdkFrameworks"])
            machine_headers = match_xcframework_slice(machine_info, machine_path, platform, machine_architectures, machine_native, files)
            machine_includes = sorted({
                "artifacts/" + machine_native["headers"],
                str(PurePosixPath("artifacts/" + machine_native["moduleMap"]).parent),
            })
            lines.append(rule("cc_library", name=prefix + "_machine_headers", hdrs=machine_headers, includes=machine_includes))
        for architecture in architectures:
            identity = (platform, configuration, architecture)
            if identity in identities:
                raise ValueError("Duplicate prepared iOS platform/configuration/architecture")
            identities.add(identity)
            name = prefix + "_" + architecture
            constraints = ["@platforms//os:" + ("macos" if platform == "macos" else "ios"), "@platforms//cpu:" + architecture]
            if platform != "macos":
                constraints.append("@apple_support//constraints:" + ("simulator" if platform == "ios-simulator" else "device"))
            arch_has_machine = has_machine and architecture in machine_architectures
            if not arch_has_machine:
                unexpected = [item for item in product["staticLibraries"] + product["swiftModules"]
                              if item["module"] == "NuxMachine" and item["architecture"] == architecture]
                if unexpected:
                    raise ValueError("Unexpected NuxMachine artifacts for unlinked architecture " + architecture)
            arch_modules = ("NuxEngine", "NuxMachine", "Nux", "Nuxie") if arch_has_machine else ("NuxEngine", "Nux", "Nuxie")
            for module in arch_modules:
                archives = [item for item in product["staticLibraries"] if item["module"] == module and item["architecture"] == architecture]
                modules = [item for item in product["swiftModules"] if item["module"] == module and item["architecture"] == architecture]
                if len(archives) != 1 or len(modules) != 1:
                    raise ValueError("Each architecture must have one " + module + " archive and Swift module")
                module_file = file_reference(modules[0]["path"], files)
                archive_file = file_reference(archives[0]["path"], files)
                if module == "NuxEngine":
                    dependencies = [":runtime"]
                elif module == "NuxMachine":
                    dependencies = [":" + name + "_NuxEngine", ":machine"]
                elif module == "Nux":
                    dependencies = [":" + name + "_NuxEngine"] + ([":" + name + "_NuxMachine"] if arch_has_machine else [])
                else:
                    dependencies = [":" + name + "_NuxEngine", ":" + name + "_Nux"] + ([":" + name + "_NuxMachine"] if arch_has_machine else [])
                if module == "Nuxie":
                    swift_headers = [item for item in product["swiftHeaders"] if item["module"] == module and item["architecture"] == architecture]
                    if len(swift_headers) != 1:
                        raise ValueError("The owning SDK Swift header is missing")
                    header = file_reference(swift_headers[0]["path"], files)
                    lines.append(rule("cc_library", name=name + "_headers", hdrs=[header], includes=[str(PurePosixPath(header).parent)], target_compatible_with=constraints))
                    dependencies.append(":" + name + "_headers")
                lines.append(rule("swift_import", name=name + "_" + module, module_name=module, swiftmodule=module_file, archives=[archive_file], deps=dependencies, data=[":" + prefix + "_resources"], target_compatible_with=constraints))
                if module == "NuxEngine":
                    # The dynamic SDK already links its runtime. Preserve its
                    # compile imports without linking the static archives again.
                    lines.append(rule("swift_import", name=name + "_engine_compile", module_name=module, swiftmodule=module_file, deps=[":" + prefix + "_native_headers"], target_compatible_with=constraints))
                elif module == "NuxMachine":
                    lines.append(rule("swift_import", name=name + "_machine_compile", module_name=module, swiftmodule=module_file, deps=[":" + name + "_engine_compile", ":" + prefix + "_machine_headers"], target_compatible_with=constraints))
                elif module == "Nux":
                    nux_compile_deps = [":" + name + "_engine_compile"] + ([":" + name + "_machine_compile"] if arch_has_machine else [])
                    lines.append(rule("swift_import", name=name + "_runtime_compile", module_name=module, swiftmodule=module_file, deps=nux_compile_deps, target_compatible_with=constraints))
            framework_deps = [":" + name + "_engine_compile", ":" + name + "_runtime_compile"] + ([":" + name + "_machine_compile"] if arch_has_machine else [])
            lines.append(rule("apple_dynamic_framework_import", name=name + "_framework", framework_imports=framework_files, deps=framework_deps, target_compatible_with=constraints))
            for mode in (["opt"] if configuration == "Release" else ["dbg", "fastbuild"]):
                setting = name + "_" + mode
                lines.append(rule("config_setting", name=setting, constraint_values=constraints, values={"compilation_mode": mode}))
                selections["sdk"][":" + setting] = ":" + name + "_Nuxie"
                selections["nux"][":" + setting] = ":" + name + "_Nux"
                selections["framework"][":" + setting] = ":" + name + "_framework"
                selections["resources"][":" + setting] = ":" + prefix + "_resources"
    if not identities:
        raise ValueError("The prepared iOS SDK contains no products")
    insert_at = 5
    lines.insert(insert_at, rule("apple_static_xcframework_import", name="runtime", xcframework_imports=directory_references(runtime_path, files), sdk_frameworks=sorted(native_frameworks)))
    if machine_path is not None:
        lines.insert(insert_at + 1, rule("apple_static_xcframework_import", name="machine", xcframework_imports=directory_references(machine_path, files), sdk_frameworks=sorted(machine_frameworks)))
    for name, selections_by_setting in selections.items():
        lines.append("alias(name = " + repr(name) + ", actual = select(" + repr(selections_by_setting) + ', no_match_error = "Prepare the selected iOS platform, architecture, and Debug/Release configuration first"))\n')
    return "".join(lines)


def android_build(receipt, root, files, dependencies):
    if receipt["runtime"].get("mode") != "published":
        raise ValueError("Downstream Android imports require the checksum-pinned published runtime")
    if not re.fullmatch(r"[0-9a-f]{64}", receipt["runtime"].get("checksum", "")):
        raise ValueError("The Android runtime checksum is missing")
    machine = receipt.get("machine")
    if machine is not None:
        if not isinstance(machine, dict) or machine.get("mode") != "published":
            raise ValueError("Downstream Android imports require the checksum-pinned published NuxMachine")
        if not re.fullmatch(r"[0-9a-f]{64}", machine.get("checksum", "")):
            raise ValueError("The Android NuxMachine checksum is missing")
    maven = receipt["maven"]
    if (maven["groupId"], maven["artifactId"], maven["version"]) != ("ai.nuxie", "nuxie-android", "0.2.0-" + receipt["sourceRevision"]):
        raise ValueError("Downstream Maven artifacts must use the source-addressed SDK coordinate")
    prefix = "ai/nuxie/nuxie-android/" + maven["version"] + "/nuxie-android-" + maven["version"]
    aar = file_reference(prefix + ".aar", files)
    file_reference(prefix + ".pom", files)
    file_reference(prefix + ".module", files)
    pom = ET.fromstring((root / (prefix + ".pom")).read_bytes())
    namespace = {"m": "http://maven.apache.org/POM/4.0.0"}
    required = []
    for item in pom.findall("m:dependencies/m:dependency", namespace):
        fields = [item.findtext("m:" + key, namespaces=namespace) for key in ("groupId", "artifactId", "version", "scope")]
        if any(value is None for value in fields) or fields[3] not in {"compile", "runtime"}:
            raise ValueError("Unsupported native SDK POM dependency")
        coordinate = ":".join(fields[:3])
        if coordinate not in dependencies:
            raise ValueError("Declare the producer POM dependency in android_dependencies: " + coordinate)
        required.append(dependencies[coordinate])
    if len(required) != len(set(required)):
        raise ValueError("POM coordinates must have distinct Bazel dependency labels")
    return ('load("@rules_android//android:rules.bzl", "aar_import")\n'
            'package(default_visibility = ["//visibility:public"])\n'
            + rule("aar_import", name="sdk", aar=aar, deps=required)
            + rule("filegroup", name="maven", srcs=["artifacts/" + path for path in sorted(files)]))


def verify(manifest_path, sdk, expected_revision, dependencies=None):
    receipt, root, files, links = inventory(manifest_path, sdk, expected_revision)
    build = ios_build(receipt, root, files) if sdk == "ios" else android_build(receipt, root, files, dependencies or {})
    build += 'exports_files(["sdk-artifacts.json"])\n'
    build += rule("filegroup", name="artifacts", srcs=["artifacts/" + name for name in sorted(files)])
    return {"files": sorted(files), "symlinks": links, "build": build}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--sdk", choices=("ios", "android"), required=True)
    parser.add_argument("--expected-revision", required=True)
    parser.add_argument("--android-dependency", action="append", default=[])
    args = parser.parse_args()
    dependencies = {}
    for dependency in args.android_dependency:
        coordinate, label = dependency.split("=", 1)
        if coordinate in dependencies:
            raise ValueError("Duplicate Android dependency coordinate: " + coordinate)
        dependencies[coordinate] = label
    print(json.dumps(verify(args.manifest.resolve(), args.sdk, args.expected_revision, dependencies)))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
