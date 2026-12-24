from pathlib import Path
import os
import sys
import tempfile
import unittest
from unittest.mock import patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'bazel'))
import lane_artifacts
import apple_handoff as apple
import pipeline


class AppleTests(unittest.TestCase):
    def test_graph(self):
        steps = pipeline.pipeline(dict(NUXIE_CI_RUNNER_POLICY_VERSION='2', NUXIE_SDK_SPLIT_LANES='1'))['steps']
        self.assertEqual([step.get('depends_on') for step in steps], [None, None, ['godot-android', 'godot-apple']])

    def test_transfer(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {
                'BUILDKITE_STEP_KEY':'godot-apple', 'BUILDKITE_BUILD_ID':'a'*36, 'BUILDKITE_JOB_ID':'b'*36
        }, clear=True), patch.object(apple, 'identity', return_value=('a'*40, 'b'*64, {'ios': {}})):
            root = Path(folder).resolve()
            with patch.object(apple, 'ROOT', root), patch.object(lane_artifacts, 'ROOT', root):
                for name in apple.PRODUCTS:
                    (root/name).parent.mkdir(parents=True, exist_ok=True)
                    (root/name).write_bytes(b'content')
                apple.transfer(True)
                for name in apple.PRODUCTS:
                    (root/name).unlink()
                os.environ.update(BUILDKITE_STEP_KEY='godot-package', BUILDKITE_BUILD_ID='c'*36)
                with self.assertRaises(ValueError):
                    apple.transfer(False)
                os.environ['BUILDKITE_BUILD_ID'] = 'a'*36
                apple.transfer(False)
                self.assertTrue(all((root/name).read_bytes() == b'content' for name in apple.PRODUCTS))
