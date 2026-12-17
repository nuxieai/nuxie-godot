"""Execute canonical platform selectors with independent subprocess recorders."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class SelectorTests(unittest.TestCase):
    def fixture(self, root):
        (root / 'scripts/bazel').mkdir(parents=True)
        for name in ('check.py', 'prepare-native.py', 'pool.py'):
            shutil.copy2(ROOT / 'scripts' / name, root / 'scripts' / name)
        (root / 'NATIVE-PINS.json').write_text(json.dumps({'godot': '4.7.2'}))
        log = root / 'calls.jsonl'
        tools = root / 'tools'
        tools.mkdir()
        (tools / 'godot').write_text('fixture engine')
        (root / 'gradlew').write_text('fixture lint')
        (root / 'scripts/subprocess.py').write_text("""import json,os
from pathlib import Path
from types import SimpleNamespace
PIPE=-1
STDOUT=-2
def record(args):
 with Path(os.environ['CALLS']).open('a') as out: out.write(json.dumps(args)+'\\n')
def check_output(args,**kwargs):
 record(args);return '4.7.2.stable.fixture'
def run(args,**kwargs):
 record(args);return SimpleNamespace(returncode=0,stdout='recorded')
""")
        (root / 'scripts/bazel/sdk.py').write_text('''import json,os
from pathlib import Path
root=Path(__file__).resolve().parents[2]
def record(platform,configuration):
 with Path(os.environ['CALLS']).open('a') as out: out.write(json.dumps([platform,configuration])+'\\n')
def android_build(configuration):
 record('android',configuration)
 artifact=root/('bridge-'+configuration+'.aar');artifact.write_bytes(configuration.encode())
 return artifact,root/'sdk-artifacts.json'
def copy_maven(manifest,destination): pass
def ios_xcframework(configuration): record('ios',configuration)
''')
        return log, dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH'], _NUXIE_POOL_NESTED='1', CALLS=str(log), GODOT_BIN=str(tools / 'godot'))

    def calls(self, path):
        return [json.loads(line) if line.startswith("[") else line.rstrip("\t").split("\t") for line in path.read_text().splitlines()]

    def test_prepare_selectors_execute_only_selected_platform_and_full_default_keeps_both(self):
        for selected, expected in [(None, [('android', 'Debug'), ('ios', 'Debug'), ('android', 'Release'), ('ios', 'Release')]),
                                   ('android', [('android', 'Debug'), ('android', 'Release')]),
                                   ('ios', [('ios', 'Debug'), ('ios', 'Release')])]:
            with self.subTest(platform=selected), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                log, env = self.fixture(root)
                result = subprocess.run([sys.executable, 'scripts/prepare-native.py', *([] if selected is None else ['--platform', selected])], cwd=root, env=env, capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.calls(log), [list(call) for call in expected])

    def test_readiness_selectors_record_no_opposite_platform_preparation_or_tools(self):
        for selected in ('android', 'ios', 'all'):
            with self.subTest(platform=selected), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                log, env = self.fixture(root)
                if selected == 'ios':
                    # An Apple-only check must succeed without any Godot/Android executable.
                    (root / 'tools/godot').unlink()
                    (root / 'gradlew').unlink()
                result = subprocess.run([sys.executable, 'scripts/check.py', '--platform', selected], cwd=root, env=env, capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                calls = self.calls(log)
                prepare = [call[1:] for call in calls if 'scripts/prepare-native.py' in call]
                self.assertEqual(prepare, [['scripts/prepare-native.py', '--platform', selected]])
                android = any('test-android' in call for call in calls)
                ios = any('scripts/check-ios.py' in call for call in calls)
                lint = any(':android-plugin:lint' in call for call in calls)
                self.assertEqual((android, ios, lint), (selected != 'ios', selected != 'android', selected != 'ios'))

    def test_actual_ci_apple_path_sets_up_pinned_godot_and_joins_before_packing(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            (root / 'scripts/bazel').mkdir(parents=True)
            shutil.copy2(ROOT / 'scripts/ci.sh', root / 'scripts/ci.sh')
            (root / 'scripts/bazel/ci-cache.sh').write_text('# fixture installation boundary\n')
            log = root / 'shell-calls.txt'
            engine = root / '.native/tools/Godot.app/Contents/MacOS/Godot'
            engine.parent.mkdir(parents=True)
            engine.write_text('fixture executable')
            engine.chmod(0o755)
            hook = root / 'fixture-shell.sh'
            hook.write_text('uname() { if [[ "${1:-}" == -m ]]; then echo arm64; else echo Darwin; fi; }\n'
                            + 'python3() { if [[ "$1" == -c ]]; then echo 4.7.2; else printf "%s\\t" "$@" >> "$CALLS"; printf "\\n" >> "$CALLS"; fi; }\n'
                            + 'function ' + str(engine) + '() { printf "4.7.2.stable.fixture\\n"; }\n')
            result = subprocess.run(['/bin/bash', 'scripts/ci.sh', '--platform', 'ios'], cwd=root,
                                    env=dict(os.environ, PATH='/usr/bin:/bin', GODOT_BIN='', BASH_ENV=str(hook), CALLS=str(log)),
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            calls = [line.rstrip('\t').split('\t') for line in log.read_text().splitlines()]
            self.assertEqual(calls, [
                ['scripts/bazel/lane_artifacts.py', 'verify', '--input', 'output/pipeline/android-products'],
                ['scripts/bazel/ios_simulator.py', '--', 'python3', 'scripts/check.py', '--platform', 'ios'],
                ['scripts/pack.py', '--require-android-handoff'],
                ['scripts/check.py', '--platform', 'portable'],
            ])

    def _run_linux_ci(self, root, path_tools, hook_body):
        (root / 'scripts/bazel').mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / 'scripts/ci.sh', root / 'scripts/ci.sh')
        (root / 'scripts/bazel/ci-cache.sh').write_text('# fixture installation boundary\n')
        (root / 'NATIVE-PINS.json').write_text(json.dumps({'godot': '4.7.2'}))
        log = root / 'calls.txt'
        hook = root / 'hook.sh'
        hook.write_text(
            'uname() { if [[ "${1:-}" == -m ]]; then echo x86_64; else echo Linux; fi; }\n'
            + hook_body
            + 'python3() { if [[ "${1:-}" == scripts/* ]]; then printf "%s\\t" "$@" >> "$CALLS"; printf "\\n" >> "$CALLS"; printf "GODOT_BIN=%s\\n" "$GODOT_BIN" >> "$CALLS"; else command python3 "$@"; fi; }\n'
        )
        env = dict(os.environ, PATH=f'{path_tools}:/usr/bin:/bin', GODOT_BIN='', BASH_ENV=str(hook), CALLS=str(log))
        result = subprocess.run(['/bin/bash', 'scripts/ci.sh', '--platform', 'android'], cwd=root, env=env,
                                capture_output=True, text=True, timeout=15)
        lines = [line.rstrip('\t').split('\t') for line in log.read_text().splitlines()] if log.exists() else []
        return result, lines

    def test_ci_linux_android_uses_matching_path_godot_without_download(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            tools = root / 'path-tools'
            tools.mkdir()
            godot = tools / 'godot'
            godot.write_text('#!/bin/sh\necho "4.7.2.stable.official.fixture"\n')
            godot.chmod(0o755)
            result, calls = self._run_linux_ci(root, tools, 'curl() { echo "unexpected curl call" >&2; return 99; }\n')
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue((root / '.native/.gdignore').is_file())
            self.assertFalse((root / '.native/tools/Godot_v4.7.2-stable_linux.x86_64').exists())
            self.assertEqual(calls, [['scripts/check.py', '--platform', 'android'], [f'GODOT_BIN={godot}']])

    def test_ci_linux_android_downloads_and_sha512_verifies_pinned_godot(self):
        import hashlib, zipfile
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            archive_name = 'Godot_v4.7.2-stable_linux.x86_64.zip'
            binary_name = 'Godot_v4.7.2-stable_linux.x86_64'
            feed = root / 'release-feed'
            feed.mkdir()
            archive = feed / archive_name
            with zipfile.ZipFile(archive, 'w') as compressed:
                compressed.writestr(binary_name, '#!/bin/sh\necho "4.7.2.stable.official.fixture"\n')
            sha512 = hashlib.sha512(archive.read_bytes()).hexdigest()
            (feed / 'SHA512-SUMS.txt').write_text(f'{sha512}  {archive_name}\n')
            tools = root / 'wrong-tools'
            tools.mkdir()
            wrong = tools / 'godot'
            wrong.write_text('#!/bin/sh\necho "4.7.1.stable.official.wrong"\n')
            wrong.chmod(0o755)
            curl_hook = f'curl() {{ local out="" url=""; while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift 2 ;; http*) url="$1"; shift ;; *) shift ;; esac; done; cp "{feed}/$(basename "$url")" "$out"; }}\n'
            result, calls = self._run_linux_ci(root, tools, curl_hook)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            staged = root / '.native/tools' / binary_name
            self.assertTrue((root / '.native/.gdignore').is_file())
            self.assertTrue(staged.is_file() and os.access(staged, os.X_OK))
            self.assertEqual(calls, [['scripts/check.py', '--platform', 'android'], [f'GODOT_BIN={staged}']])
            staged.unlink()
            (feed / 'SHA512-SUMS.txt').write_text(f'{"0" * 128}  {archive_name}\n')
            bad, _ = self._run_linux_ci(root, tools, curl_hook)
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn('SHA-512 mismatch', bad.stderr)
            self.assertFalse(staged.exists())

    def test_invalid_selector_fails_before_invoking_any_tool(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log, env = self.fixture(root)
            result = subprocess.run([sys.executable, 'scripts/prepare-native.py', '--platform', 'wrong'], cwd=root, env=env, capture_output=True, timeout=15)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(log.exists())


if __name__ == '__main__':
    unittest.main()
