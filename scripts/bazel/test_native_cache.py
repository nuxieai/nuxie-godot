import hashlib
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
            args = ('ios', pin['revision'], ['--configuration', 'Debug', '--platform', 'ios-simulator',
                                             '--architecture', 'arm64'], Path(temp).resolve())
            product = Path(temp).resolve() / 'source'
            product.mkdir()
            (product / 'file').write_bytes(b'x')
            (product / 'licenses').mkdir()
            (product / 'licenses/LICENSE').write_bytes(b'x')
            (product / 'extra').write_bytes(b'y')
            (product / cache.MANIFEST).write_text(json.dumps(dict(schemaVersion=1, sdk='ios',
                sourceRevision=pin['revision'], sourceDirty=False,
                runtime=dict(checksum='c'*64, sourceCommit='b'*40),
                products=[dict(platform='ios-simulator', configuration='Debug', architectures=['arm64'])],
                artifacts=[dict(path=name, size=1, sha256=hashlib.sha256(b'x').hexdigest())
                           for name in ['file','licenses/LICENSE']])))
            self.assertTrue(cache.reuse(entry, product, *args, save=True))
            output = Path(temp).resolve() / 'restored'
            self.assertTrue(cache.reuse(entry, output, *args))
            self.assertFalse((output / 'extra').exists())
            self.assertTrue(cache.reuse(entry, output, *args))
            with self.assertRaises(ValueError):
                cache.reuse(entry, output.parent.parent / 'escaped', *args)
            self.assertFalse(cache.reuse(entry, output.parent / 'wrong', 'ios', pin['revision'],
                                         ['--configuration','Release','--platform','ios-device'], args[-1]))
            self.assertTrue(cache.reuse(entry, product, *args, save=True))
            (entry / 'file').write_bytes(b'!')
            self.assertEqual((output / 'file').read_bytes(), b'x')
            self.assertFalse(cache.reuse(entry, Path(temp).resolve() / 'bad', *args))
            self.assertFalse(entry.exists())
