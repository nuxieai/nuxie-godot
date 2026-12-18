#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/bazel/ci-cache.sh
platform=all
if [[ $# != 0 ]]; then
  [[ $# == 2 && "$1" == --platform && ( "$2" == ios || "$2" == android ) ]] || { echo "Expected --platform android|ios or no arguments" >&2; exit 1; }
  platform="$2"
fi
if [[ "$platform" == ios ]]; then
  python3 scripts/bazel/lane_artifacts.py verify --input output/pipeline/android-products
fi
if [[ "$platform" == all ]]; then
export NUXIE_BAZEL_JOBS="${NUXIE_BAZEL_JOBS:-2}"

export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PATH="$JAVA_HOME/bin:$PATH"
"$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
  "platforms;android-36" "build-tools;36.0.0" "ndk;29.0.14206865" \
  "cmake;3.22.1"
fi

godot_version=$(python3 -c 'import json; d=json.load(open("NATIVE-PINS.json")); print((d.get("host") or {}).get("godot") or d["godot"])')
host_os=$(uname -s)
host_arch=$(uname -m)
if [[ "$host_os" == Darwin ]]; then
  archive="Godot_v${godot_version}-stable_macos.universal.zip"
  staged_bin="$PWD/.native/tools/Godot.app/Contents/MacOS/Godot"
elif [[ "$host_os" == Linux ]]; then
  [[ "$host_arch" == x86_64 ]] || { echo "Unsupported Linux architecture for pinned Godot: $host_arch" >&2; exit 1; }
  archive="Godot_v${godot_version}-stable_linux.x86_64.zip"
  staged_bin="$PWD/.native/tools/Godot_v${godot_version}-stable_linux.x86_64"
else
  echo "Unsupported OS for CI Godot setup: $host_os" >&2
  exit 1
fi

godot_matches() {
  local candidate="${1:-}"
  [[ -n "$candidate" && -x "$candidate" ]] || return 1
  local installed_version
  installed_version=$("$candidate" --version 2>/dev/null || true)
  [[ "$installed_version" == "$godot_version.stable."* ]]
}

mkdir -p .native
touch .native/.gdignore
if godot_matches "${GODOT_BIN:-}"; then
  export GODOT_BIN
elif path_godot=$(command -v godot 2>/dev/null || true) && godot_matches "$path_godot"; then
  export GODOT_BIN="$path_godot"
elif godot_matches "$staged_bin"; then
  export GODOT_BIN="$staged_bin"
else
  mkdir -p .native/tools
  release_url="https://github.com/godotengine/godot-builds/releases/download/${godot_version}-stable"
  download_dir=$(mktemp -d "$PWD/.native/tools/download.XXXXXX")
  trap 'rm -rf "${download_dir:-}"' EXIT
  curl --fail --location --retry 3 "$release_url/$archive" -o "$download_dir/$archive"
  curl --fail --location --retry 3 "$release_url/SHA512-SUMS.txt" -o "$download_dir/SHA512-SUMS.txt"
  (
    cd "$download_dir"
    python3 - "$archive" "SHA512-SUMS.txt" <<'PY'
import hashlib, pathlib, sys
name, sums_path = sys.argv[1:3]
matches = [line.split()[0] for line in pathlib.Path(sums_path).read_text().splitlines()
           if len(line.split()) >= 2 and line.split()[1] == name]
if len(matches) != 1:
    raise SystemExit(f'Expected one SHA-512 entry for {name}')
digest = hashlib.sha512()
with open(name, 'rb') as handle:
    for chunk in iter(lambda: handle.read(1024 * 1024), b''):
        digest.update(chunk)
if digest.hexdigest() != matches[0]:
    raise SystemExit(f'SHA-512 mismatch for {name}')
PY
    if [[ "$host_os" == Darwin ]]; then
      ditto -x -k "$archive" extracted
      test -x extracted/Godot.app/Contents/MacOS/Godot
    else
      python3 - "$archive" "Godot_v${godot_version}-stable_linux.x86_64" <<'PY'
import pathlib, sys, zipfile
archive_path, member = sys.argv[1:3]
stage = pathlib.Path('extracted')
stage.mkdir()
with zipfile.ZipFile(archive_path) as compressed:
    for entry in compressed.infolist():
        relative = pathlib.PurePosixPath(entry.filename)
        if relative.is_absolute() or '..' in relative.parts or '\\' in entry.filename:
            raise SystemExit(f'Unsafe archive path: {entry.filename}')
        if (entry.external_attr >> 16) & 0o170000 == 0o120000:
            raise SystemExit(f'Symlinks are not permitted in Linux Godot archive: {entry.filename}')
    if member not in compressed.namelist():
        raise SystemExit(f'Missing {member} in {archive_path}')
    compressed.extractall(stage)
(stage / member).chmod(0o755)
PY
      test -x "extracted/Godot_v${godot_version}-stable_linux.x86_64"
    fi
  )
  if [[ "$host_os" == Darwin ]]; then
    rm -rf .native/tools/Godot.app
    mv "$download_dir/extracted/Godot.app" .native/tools/Godot.app
  else
    rm -rf "$staged_bin"
    mv "$download_dir/extracted/Godot_v${godot_version}-stable_linux.x86_64" "$staged_bin"
  fi
  rm -rf "$download_dir"
  trap - EXIT
  godot_matches "$staged_bin"
  export GODOT_BIN="$staged_bin"
fi

if [[ "$platform" == android ]]; then
  python3 scripts/check.py --platform android
elif [[ "$platform" == ios ]]; then
  python3 scripts/bazel/ios_simulator.py -- python3 scripts/check.py --platform ios
  python3 scripts/pack.py --require-android-handoff
  python3 scripts/check.py --platform portable
else
  python3 scripts/bazel/ios_simulator.py -- python3 scripts/check.py
  python3 scripts/pack.py
  python3 scripts/check.py --platform portable
fi
