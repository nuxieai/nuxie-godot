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
            product = Path(temp) / 'source'
            product.mkdir()
            (product / 'file').write_bytes(b'x')
            (product / 'extra').write_bytes(b'y')
            (product / cache.MANIFEST).write_text(json.dumps(dict(schemaVersion=1, sdk='ios',
                sourceRevision=pin['revision'], sourceDirty=False,
                artifacts=[dict(path='file', size=1, sha256=hashlib.sha256(b'x').hexdigest())])))
            self.assertTrue(cache.reuse(entry, product, 'ios', pin['revision'], save=True))
            output = Path(temp) / 'restored'
            self.assertTrue(cache.reuse(entry, output, 'ios', pin['revision']))
            self.assertFalse((output / 'extra').exists())
            (entry / 'file').write_bytes(b'!')
            self.assertEqual((output / 'file').read_bytes(), b'x')
            self.assertFalse(cache.reuse(entry, Path(temp) / 'bad', 'ios', pin['revision']))
            self.assertFalse(entry.exists())
