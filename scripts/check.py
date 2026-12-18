#!/usr/bin/env python3
"""Readiness; default runs portable behavior and both native platform oracles."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent


def step_timeout(args):
    if os.environ.get('_NUXIE_SDK_SNAPSHOT') == '1':
        return 86400
    if (os.environ.get('CI') in ('1', 'true') or os.environ.get('NUXIE_CI_RUNNER_POLICY_VERSION') == '2') and any(
        part in ('scripts/prepare-native.py', 'scripts/check-ios.py') for part in args
    ):
        return 3600
    return 900


def run(args, cwd=ROOT, env=None):
    result = subprocess.run(args, cwd=cwd, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=step_timeout(args))
    print(result.stdout, flush=True)
    if result.returncode or 'SCRIPT ERROR:' in result.stdout:
        raise SystemExit('Check failed: ' + ' '.join(args))


def portable():
    pins = json.loads((ROOT / 'NATIVE-PINS.json').read_text())
    godot_version = (pins.get('host') or {}).get('godot') or pins['godot']
    staged = [
        ROOT / '.native/tools/Godot.app/Contents/MacOS/Godot',
        ROOT / '.native/tools' / ('Godot_v' + godot_version + '-stable_linux.x86_64'),
    ]
    candidates = [os.environ.get('GODOT_BIN'), *(str(path) for path in staged), shutil.which('godot')]
    engine = next((candidate for candidate in candidates if candidate and Path(candidate).is_file()), '')
    if not engine:
        raise SystemExit('Install the pinned Godot editor or set GODOT_BIN')
    version = subprocess.check_output([engine, '--version'], text=True).strip()
    if not version.startswith(godot_version + '.stable.'):
        raise SystemExit('Use the pinned Godot editor: ' + godot_version)
    run(['python3', '-m', 'unittest', 'discover', '-s', 'tests', '-p', 'test_*.py'])
    with tempfile.TemporaryDirectory(prefix='nuxie-godot-') as godot_home:
        home_path = Path(godot_home)
        data_home = home_path / 'data'
        config_home = home_path / 'config'
        cache_home = home_path / 'cache'
        for directory in (data_home, config_home, cache_home):
            directory.mkdir()
        godot_env = dict(
            os.environ,
            HOME=godot_home,
            XDG_DATA_HOME=str(data_home),
            XDG_CONFIG_HOME=str(config_home),
            XDG_CACHE_HOME=str(cache_home),
        )
        run([engine, '--headless', '--editor', '--path', str(ROOT), '--import'], env=godot_env)
        run([engine, '--headless', '--path', str(ROOT), '--script', 'tests/godot/client-test.gd'], env=godot_env)
        if (ROOT / 'examples/sdk-lab/addons/nuxie/native-pins.json').is_file():
            run([engine, '--headless', '--editor', '--path', str(ROOT / 'examples/sdk-lab'), '--import'], env=godot_env)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--phase', choices=('portable', 'android', 'ios'))
    parser.add_argument('--platform', choices=('all', 'portable', 'android', 'ios'), default='all')
    args = parser.parse_args()
    selected = args.phase or args.platform
    from pool import dispatch
    status = dispatch('check', ['--phase' if args.phase else '--platform', selected])
    if status is not None: raise SystemExit(status)
    if selected == 'portable' or args.phase is None and selected in ('all', 'android'):
        portable()
    if selected in ('all', 'android'):
        run(['python3', 'scripts/bazel/sdk.py', 'test-android'])
    if selected != 'portable':
        run(['python3', 'scripts/prepare-native.py', '--platform', selected])
    if selected in ('all', 'android'):
        # Gradle lint remains an independent upstream analysis oracle.
        run(['./gradlew', ':android-plugin:lint'])
    if selected in ('all', 'ios'):
        run(['python3', 'scripts/check-ios.py'])


if __name__ == '__main__':
    main()
