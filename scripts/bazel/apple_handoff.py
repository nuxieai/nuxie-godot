"""Pass the tested bridge and exact SDK producer inventories to the join job."""
import os
from pathlib import Path
import json
import sys
import tarfile
import tempfile

from lane_artifacts import ROOT, LIMIT, identity, build_identity, bundle_path, safe_file, sha256

PRODUCTS = [
    '.native/artifacts/ios/Debug', '.native/artifacts/ios/Release',
    '.native/licenses/Godot.txt', '.native/licenses/Godot-COPYRIGHT.txt',
    '.native/licenses/Nuxie-iOS.txt',
    *(f'ios-plugin/.build/xcframework/{name}.{variant}.xcframework'
      for name in ('NuxieGodotBridge', 'nuxie_godot_plugin') for variant in ('debug', 'release')),
]


def transfer(export):
    revision, pins, native_pins = identity()
    build = build_identity(producer=export)
    if not build or os.environ.get('BUILDKITE_STEP_KEY') != ('godot-apple' if export else 'godot-package'):
        raise ValueError('Require the Apple producer and package steps of the same build')
    receipt = dict(schema=1, step='godot-apple', commit=revision, pins=pins, build=build['buildId'])
    folder = bundle_path(ROOT / 'output/pipeline/apple-products')
    if export:
        folder.mkdir(parents=True)
        archive = folder / 'apple.tar'
        from native_prepare import supplied_artifacts
        from native_cache import copy_product
        with tempfile.TemporaryDirectory(dir=folder) as temp, tarfile.open(archive, 'x') as tar:
            for name in PRODUCTS:
                source = bundle_path(ROOT / name)
                if name.startswith('.native/artifacts/ios/'):
                    config = source.name
                    pin = native_pins['ios']
                    supplied = supplied_artifacts('ios', pin, config)
                    if supplied:
                        source = Path(temp) / config
                        copy_product(supplied.parent, source, 'ios', pin['revision'], [
                            '--configuration', config, '--platform', 'ios-device', '--platform', 'ios-simulator'], selected=supplied)
                tar.add(source, arcname=name)
        if archive.stat().st_size > LIMIT:
            raise ValueError('Apple handoff over budget')
        receipt['sha256'] = sha256(archive)
        (folder / 'receipt.json').write_text(json.dumps(receipt))
        return
    archive = safe_file(folder, 'apple.tar')
    if archive.stat().st_size > LIMIT or json.loads(safe_file(folder, 'receipt.json').read_text()) != {
            **receipt, 'sha256': sha256(archive)}:
        raise ValueError('Apple handoff identity or bytes changed')
    with tempfile.TemporaryDirectory(dir=ROOT) as temp, tarfile.open(archive, 'r:') as tar:
        stage = Path(temp)
        total = 0
        for index, member in enumerate(tar):
            total += member.size
            if total > LIMIT or index >= 50000 or '..' in Path(member.name).parts or not any(
                    member.name == name or member.name.startswith(name + '/') for name in PRODUCTS):
                raise ValueError('Unexpected Apple handoff member')
            tar.extract(member, path=stage, filter='data')
        for name in PRODUCTS:
            target = bundle_path(ROOT / name)
            source = stage / name
            if source.is_symlink() or target.exists():
                raise ValueError('Expected fresh product destination and regular producer root')
            target.parent.mkdir(parents=True, exist_ok=True)
            source.rename(target)
        (ROOT / '.native/.gdignore').touch()


if __name__ == '__main__':
    operation, = sys.argv[1:]
    transfer({'export': True, 'restore': False}[operation])
