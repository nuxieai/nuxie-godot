import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import native_cache as cache


class ProductCacheTests(unittest.TestCase):
    def test_identity_and_corruption(self):
        with tempfile.TemporaryDirectory() as temp, patch.dict(os.environ, {
            'BUILDKITE': 'true', 'BUILDKITE_BRANCH': 'main', 'BUILDKITE_PULL_REQUEST': 'false',
            'BUILDKITE_PIPELINE_SLUG': 'nuxie-flutter-ci', 'NUXIE_CI_RUNNER_POLICY_VERSION': '2',
            'NUXIE_BUILDKITE_CACHE_ROOT': temp,
        }), patch.object(cache.subprocess, 'check_output', return_value='Xcode 27'):
            pin = dict(repository='https://github.com/nuxieai/nuxie-ios.git', revision='1'*40)
            entry = cache.location('ios', pin, ['Debug'])
            self.assertIsNotNone(entry)
            self.assertNotEqual(entry, cache.location('ios', pin, ['Release']))
            os.environ['BUILDKITE_PIPELINE_SLUG'] = 'nuxie-runtime-release'
            self.assertEqual(entry, cache.location('ios', pin, ['Debug']))
            os.environ['BUILDKITE_PULL_REQUEST'] = '10'
            self.assertIsNone(cache.location('ios', pin, ['Debug']))
            from test_native_artifacts import NativeArtifactsTests
            fixture = NativeArtifactsTests()
            fixture.root = Path(temp).resolve() / 'source'
            fixture.write('file', b'x')
            fixture.write('licenses/LICENSE')
            fixture.ios()
            product = fixture.root
            args = ('ios', pin['revision'], ['--configuration', 'Release', '--platform', 'ios-simulator'],
                    Path(temp).resolve())
            (product / 'extra').write_bytes(b'y')
            self.assertTrue(cache.reuse(entry, product, *args, save=True))
            output = Path(temp).resolve() / 'restored'
            self.assertTrue(cache.reuse(entry, output, *args))
            self.assertFalse((output / 'extra').exists())
            self.assertTrue(cache.reuse(entry, output, *args))
            (output / 'stale').write_bytes(b'wrong')
            self.assertFalse(cache.reuse(entry, output, *args))
            (output / 'stale').unlink()
            with self.assertRaises(ValueError):
                cache.reuse(entry, output.parent.parent / 'escaped', *args)
            self.assertFalse(cache.reuse(entry, output.parent / 'wrong', 'ios', pin['revision'],
                                         ['--configuration','Release','--platform','ios-device'], args[-1]))
            self.assertTrue(cache.reuse(entry, product, *args, save=True))
            (entry / 'file').write_bytes(b'!')
            self.assertEqual((output / 'file').read_bytes(), b'x')
            self.assertFalse(cache.reuse(entry, Path(temp).resolve() / 'bad', *args))
            self.assertFalse(entry.exists())

            self.assertTrue(cache.reuse(entry, product, *args, save=True))
            manifest = entry / cache.MANIFEST
            receipt = json.loads(manifest.read_text())
            receipt['products'][0]['swiftModules'][0]['path'] = 'missing'
            manifest.write_text(json.dumps(receipt))
            self.assertFalse(cache.reuse(entry, output, *args))
            self.assertFalse(entry.exists())

    def test_populated_android_repository(self):
        from test_native_artifacts import NativeArtifactsTests, REVISION
        import hashlib
        with tempfile.TemporaryDirectory() as temp:
            checkout = Path(temp).resolve()
            output = checkout / 'prepared'
            entry = checkout / 'cache' / ('a' * 64)
            fixture = NativeArtifactsTests()
            fixture.root = output
            fixture.write('licenses/LICENSE')
            prefix = 'ai/nuxie/nuxie-android/0.2.0-' + REVISION + '/nuxie-android-0.2.0-' + REVISION
            fixture.write(prefix + '.aar.sha256', hashlib.sha256(b'artifact').hexdigest().encode())
            fixture.android()
            (output / '.sdk-prepare.lock').touch()
            args = (entry, output, 'android', REVISION, [], checkout)
            self.assertTrue(cache.reuse(*args, save=True))
            self.assertTrue(cache.reuse(*args))
            (output / (prefix + '-stale.aar')).touch()
            self.assertFalse(cache.reuse(*args))
