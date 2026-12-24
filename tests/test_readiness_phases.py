import importlib.util
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
from types import SimpleNamespace
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('godot_readiness',ROOT/'scripts/check.py')
check=importlib.util.module_from_spec(spec);spec.loader.exec_module(check)

class ReadinessPhaseTests(unittest.TestCase):
    def execute(self,phase):
        calls=[]
        with patch.object(sys,'argv',['check.py','--phase',phase]),patch.dict(sys.modules,{'pool':SimpleNamespace(dispatch=lambda *a:None)}),patch.object(check,'run',side_effect=calls.append),patch.object(check,'portable',side_effect=lambda:calls.append(['portable'])):
            check.main()
        return calls

    def test_android_phase_does_not_repeat_godot_or_apple_checks(self):
        self.assertEqual(self.execute('android'),[['python3','scripts/bazel/sdk.py','test-android'],['python3','scripts/prepare-native.py','--platform','android'],['./gradlew',':android-plugin:lint']])

    def test_apple_phase_has_only_apple_preparation_and_check(self):
        self.assertEqual(self.execute('ios'),[['python3','scripts/prepare-native.py','--platform','ios'],['python3','scripts/check-ios.py']])

    def test_portable_phase_does_not_prepare_native_products(self):
        self.assertEqual(self.execute('portable'),[['portable']])

    def test_portable_resolves_staged_linux_godot_when_unset(self):
        import json,os,shutil,tempfile
        for pins_doc in (
            {'godot':'4.7.2'},
            {'schemaVersion':2,'wrapper':'godot','version':'0.15.0','host':{'godot':'4.7.2'}},
        ):
            with self.subTest(pins=pins_doc), tempfile.TemporaryDirectory() as directory:
                root=Path(directory)
                (root/'NATIVE-PINS.json').write_text(json.dumps(pins_doc))
                staged=root/'.native/tools/Godot_v4.7.2-stable_linux.x86_64'
                staged.parent.mkdir(parents=True)
                staged.write_text('binary')
                runs=[]
                def record(args, **kwargs):
                    env=kwargs.get('env')
                    if env is not None:
                        self.assertTrue(Path(env['XDG_DATA_HOME']).is_dir())
                        self.assertTrue(Path(env['XDG_CONFIG_HOME']).is_dir())
                        self.assertTrue(Path(env['XDG_CACHE_HOME']).is_dir())
                    runs.append(args)
                with patch.object(check,'ROOT',root),patch.dict(os.environ,{'GODOT_BIN':''}),patch.object(shutil,'which',return_value=None),patch.object(check.subprocess,'check_output',return_value='4.7.2.stable.official'),patch.object(check,'run',side_effect=record):
                    check.portable()
                self.assertEqual(runs[1][0],str(staged))

    def test_ci_native_prepare_timeout_extends_past_900s_while_portable_stays_bounded(self):
        import os
        with patch.dict(os.environ,{'_NUXIE_SDK_SNAPSHOT':'','NUXIE_CI_RUNNER_POLICY_VERSION':'2','CI':'1'}):
            self.assertEqual(check.step_timeout(['python3','scripts/prepare-native.py','--platform','ios']),3600)
            self.assertEqual(check.step_timeout(['python3','scripts/check-ios.py']),3600)
            self.assertEqual(check.step_timeout(['godot','--headless','--import']),900)
