"""Bounded, agent-local cache for verified, pinned native SDK products."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile

MANIFEST = 'sdk-artifacts.json'
PIPELINES = {'nuxie-' + name + '-ci' for name in ('flutter', 'react-native', 'godot', 'unity', 'ue')}
PIPELINES.add('nuxie-runtime-release')


def location(sdk, pin, options):
    root = os.environ.get('NUXIE_BUILDKITE_CACHE_ROOT')
    if (not root or not Path(root).is_absolute() or os.environ.get('BUILDKITE') != 'true'
            or os.environ.get('BUILDKITE_PIPELINE_SLUG') not in PIPELINES
            or os.environ.get('BUILDKITE_BRANCH') != 'main'
            or os.environ.get('BUILDKITE_PULL_REQUEST') != 'false'
            or os.environ.get('NUXIE_CI_RUNNER_POLICY_VERSION') != '2'
            or pin['repository'] != f'https://github.com/nuxieai/nuxie-{sdk}.git'
            or not re.fullmatch('[0-9a-f]{40}', pin['revision'])):
        return None
    tool = (['xcodebuild', '-version'] if sdk == 'ios' else ['java', '-version'])
    try:
        version = subprocess.check_output(tool, stderr=subprocess.STDOUT, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return None
    # The source commit pins the runtime checksum and producer tool versions.
    key = [sdk, pin['repository'], pin['revision'], options, platform.system(), platform.machine(), version]
    return Path(root) / 'native-products-v1' / hashlib.sha256(json.dumps(key).encode()).hexdigest()


def copy_product(source, output, sdk, revision):
    from native_artifacts import inventory
    manifest = source / MANIFEST
    if source.is_symlink() or manifest.is_symlink():
        raise ValueError('Unsafe cached producer')
    _, root, files, links = inventory(manifest, sdk, revision)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        stage = Path(temp) / 'bundle'
        stage.mkdir()
        for name in [*files, MANIFEST]:
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(root / name, path)
        for name, target in sorted(links.items(), key=lambda item: -len(Path(item[0]).parts)):
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to(target)
        inventory(stage / MANIFEST, sdk, revision)
        os.replace(stage, output)


def reuse(entry, output, sdk, revision, *, save=False):
    if entry is None or output.is_symlink():
        return False
    try:
        cache = entry.parent
        cache.mkdir(mode=0o700, exist_ok=True)
        if cache.is_symlink():
            return False
        with (cache / '.lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            if save:
                if entry.exists():
                    return False
                copy_product(output, entry, sdk, revision)
                # Retain several SDK revisions without accumulating per-build copies.
                entries = [p for p in cache.iterdir() if re.fullmatch('[0-9a-f]{64}', p.name)
                           and p.is_dir() and not p.is_symlink()]
                for old in sorted(entries, key=lambda p: p.stat().st_mtime, reverse=True)[12:]:
                    shutil.rmtree(old)
                return True
            if not entry.is_dir() or (output.exists() and any(output.iterdir())):
                return False
            try:
                copy_product(entry, output, sdk, revision)
            except (ValueError, KeyError, TypeError, AttributeError, FileNotFoundError):
                if not entry.is_symlink():
                    shutil.rmtree(entry)
                return False
            os.utime(entry, None)
            print('Reused verified native product', sdk, revision, flush=True)
            return True
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        print('Native cache unavailable:', type(error).__name__, flush=True)
        return False
