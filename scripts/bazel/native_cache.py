"""Bounded, agent-local cache for verified, pinned native SDK products."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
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


def validate(manifest, sdk, revision, options):
    from native_artifacts import inventory
    result = inventory(manifest, sdk, revision)
    receipt, _, files, _ = result
    runtime = receipt['runtime']
    if not re.fullmatch('[a-f0-9]{64}', runtime['checksum']) or 'licenses/LICENSE' not in files:
        raise ValueError('Missing runtime checksum or SDK license')
    if sdk == 'android':
        maven = receipt['maven']
        version = '0.2.0-' + revision
        prefix = f'ai/nuxie/nuxie-android/{version}/nuxie-android-{version}.'
        if (runtime['mode'] != 'published' or maven['groupId'] != 'ai.nuxie'
                or maven['artifactId'] != 'nuxie-android' or maven['version'] != version
                or any(prefix + ext not in files for ext in ('aar', 'aar.sha256', 'pom', 'module'))):
            raise ValueError('Unexpected Android Maven producer')
        checksum = (result[1] / (prefix + 'aar.sha256')).read_text().strip()
        if checksum != files[prefix + 'aar']['sha256']:
            raise ValueError('Incorrect Android AAR sidecar')
    else:
        from native_artifacts import ios_build
        try:
            ios_build(receipt, result[1], files)
        except (plistlib.InvalidFileException, IndexError, OSError) as error:
            raise ValueError('Invalid Apple product references') from error
        defaults = {'ios-device': ['arm64'], 'ios-simulator': ['arm64', 'x86_64'], 'macos': ['arm64', 'x86_64']}
        def values(flag):
            return [value for key, value in zip(options, options[1:]) if key == flag]
        config, = values('--configuration')
        expected = sorted((p, config, sorted(values('--architecture') or defaults[p])) for p in values('--platform'))
        actual = sorted((p['platform'], p['configuration'], sorted(p['architectures'])) for p in receipt['products'])
        if not expected or actual != expected or not re.fullmatch('[0-9a-f]{40}', runtime['sourceCommit']):
            raise ValueError('Unexpected Apple product set')
    return result


def copy_product(source, output, sdk, revision, options, *, selected=None):
    manifest = selected or source / MANIFEST
    if source.is_symlink() or manifest.is_symlink():
        raise ValueError('Unsafe cached producer')
    _, root, files, links = validate(manifest, sdk, revision, options)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        stage = Path(temp) / 'bundle'
        stage.mkdir()
        shutil.copy2(manifest, stage / MANIFEST)
        for name in files:
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(root / name, path)
        for name, target in sorted(links.items(), key=lambda item: -len(Path(item[0]).parts)):
            path = stage / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.symlink_to(target)
        validate(stage / MANIFEST, sdk, revision, options)
        os.replace(stage, output)


def reuse(entry, output, sdk, revision, options, checkout, *, save=False):
    if entry is None:
        return False
    if (output.is_symlink() or not output.resolve().is_relative_to(checkout) or output.resolve() == checkout
            or output.resolve() != output.absolute()):
        raise ValueError('Unsafe cache destination outside owning checkout')
    source = checkout / '.native' / sdk
    if source.is_symlink() or (source.exists() and subprocess.check_output(
            ['git', 'status', '--porcelain'], cwd=source, text=True).strip()):
        raise ValueError('Preserving modified or symlinked native checkout')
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
                copy_product(output, entry, sdk, revision, options)
                # Retain several SDK revisions without accumulating per-build copies.
                entries = [p for p in cache.iterdir() if re.fullmatch('[0-9a-f]{64}', p.name)
                           and p.is_dir() and not p.is_symlink()]
                for old in sorted(entries, key=lambda p: p.stat().st_mtime, reverse=True)[12:]:
                    shutil.rmtree(old)
                return True
            if not entry.is_dir() or entry.is_symlink():
                return False
            try:
                if output.exists() and any(output.iterdir()):
                    # Never replace unrelated Maven coordinates in a populated repository.
                    validate(entry / MANIFEST, sdk, revision, options)
                    try:
                        if (output / MANIFEST).is_symlink() or (output / MANIFEST).read_bytes() != (entry / MANIFEST).read_bytes():
                            return False
                        _, _, files, links = validate(output / MANIFEST, sdk, revision, options)
                        actual = {path.relative_to(output).as_posix() for path in output.rglob('*')
                                  if path.is_symlink() or not path.is_dir()}
                        lockfile = output / '.sdk-prepare.lock'
                        if sdk == 'android' and not lockfile.is_symlink() and lockfile.is_file():
                            actual.discard(lockfile.name)
                        if actual != {MANIFEST, *files, *links}:
                            return False
                    except (OSError, ValueError, KeyError, TypeError, AttributeError):
                        return False
                else:
                    copy_product(entry, output, sdk, revision, options)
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
