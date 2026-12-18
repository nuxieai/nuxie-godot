#!/usr/bin/env python3
"""Submit this SDK's existing frontend to the shared, capability-selected pool."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
SDK = 'godot'
OUTPUTS = ['android-plugin/build/libs', 'build/libs', 'android-plugin/build/outputs', 'android-plugin/build/reports', 'android-plugin/build/test-results', '.native/artifacts', '.native/test-evidence', '.native/build', 'dist', '.native/maven', '.native/licenses', 'ios-plugin/.build/xcframework', 'addons/nuxie/android/bin', 'addons/nuxie/android/maven', 'addons/nuxie/ios', 'addons/nuxie/artifact-checksums.json']


# Each full check is a sequence of independently placed, capability-declared phases.
CHECK_PHASES = {'portable': ('portable', ['godot@4.7.2']), 'android': ('portable', ['android', 'java17']), 'ios': ('macos', ['xcode'])}


def selection(mode, arguments, command=None, selected_platform=None):
    if mode == 'check' and '--phase' in arguments:
        index = arguments.index('--phase')
        if index + 1 >= len(arguments) or arguments[index + 1] not in CHECK_PHASES:
            raise ValueError('Unknown SDK check phase')
        platform, requirements = CHECK_PHASES[arguments[index + 1]]
        return platform, list(requirements)
    selected = 'android' if mode == 'prepare-native' and SDK in ('react-native', 'unity') else 'all'
    for i, arg in enumerate(arguments):
        if arg == '--platform' and i + 1 < len(arguments): selected = arguments[i + 1]
        elif arg.startswith('--platform='): selected = arg.split('=', 1)[1]
    if selected_platform is not None: selected = selected_platform
    command = command or (arguments[0] if arguments else '')
    requirements = set()
    apple = False
    if SDK == 'android':
        requirements.add('android')
    elif mode == 'sdk':
        if command == 'build-native':
            apple = selected in ('ios', 'all')
            if selected in ('android', 'all'): requirements.add('android')
        elif command.endswith('-ios'):
            apple = True
        elif command.endswith('-android'):
            requirements.add('android')
    elif mode == 'check-ios':
        apple = True
    else:
        apple = selected in ('ios', 'all')
        if mode in ('prepare-native', 'prepare-android') and SDK == 'unity': apple = False
        if mode == 'prepare-android': apple = False
        if selected in ('android', 'all'): requirements.add('android')
        if mode == 'check':
            requirements.update({'react-native': ['node'], 'flutter': [],
                'godot': [] if selected == 'ios' else ['godot'], 'unity': ['unity@6000.6.7f1'], 'ue': ['unreal@5.8']}.get(SDK, []))
    if 'godot' in requirements:
        pins = json.loads((ROOT / 'NATIVE-PINS.json').read_text())
        version = (pins.get('host') or {}).get('godot') or pins['godot']
        requirements.remove('godot'); requirements.add('godot@' + version)
    if (mode == 'gradle' or (mode == 'check' and 'android' in requirements)
            or (SDK == 'android' and mode == 'sdk' and command in ('check', 'lint', 'api-check', 'providers'))):
        requirements.add('java17')
    if mode == 'gradle':
        apple = False; requirements = {'android', 'java17'}
    if apple: requirements.add('xcode')
    return ('macos' if apple else 'portable'), sorted(requirements)


def gradle_tasks(arguments):
    values = iter(arguments)
    tasks = []
    takes_value = {'--tests', '--args', '--configuration', '--dependency', '--dependency-verification', '-P', '--project-prop', '-D', '--system-prop', '-p', '--project-dir', '-g', '--gradle-user-home', '-I', '--init-script',
                   '-c', '--settings-file', '-b', '--build-file', '-x', '--exclude-task',
                   '--include-build', '--project-cache-dir', '--console', '--warning-mode',
                   '--max-workers', '--priority', '--configuration-cache-problems'}
    for value in values:
        if value in takes_value: next(values, None)
        elif not value.startswith('-'): tasks.append(value.rsplit(':', 1)[-1])
    return tasks


def gradle_worker_arguments(arguments):
    values = iter(arguments); result = []; workers = int(os.environ.get('NUXIE_BAZEL_CPU', '2'))
    for value in values:
        if value == '--max-workers': workers = min(workers, int(next(values)))
        elif value.startswith('--max-workers='): workers = min(workers, int(value.split('=', 1)[1]))
        elif value not in ('--daemon', '--no-daemon'): result.append(value)
    if workers < 1: raise ValueError('Gradle worker count must be positive')
    return [*result, '--no-daemon', '--max-workers=' + str(workers)]


def caller_gradle_context(arguments):
    if any(os.environ.get(name) for name in ('GRADLE_USER_HOME', 'GRADLE_OPTS', 'JAVA_OPTS', 'JAVA_TOOL_OPTIONS', 'JDK_JAVA_OPTIONS', '_JAVA_OPTIONS')): return True
    # These options select caller-owned configuration, caches or persistent
    # daemon/watch operations, rather than the SDK's declared build inputs.
    local = {'--system-prop', '--init-script', '--settings-file', '--build-file', '--gradle-user-home',
             '--project-cache-dir', '--include-build', '--offline', '--stop', '--status',
             '--foreground', '--daemon', '--continuous', '-t', '--write-locks',
             '--update-locks', '--write-verification-metadata', '--export-keys', '--profile'}
    values = iter(arguments); project_directory = Path.cwd().resolve()
    for value in values:
        if value.split('=', 1)[0] in local or value.startswith(('-I', '-c', '-b', '-g', '-D')): return True
        project = next(values, None) if value in ('-p', '--project-dir') else value.partition('=')[2] if value.startswith('--project-dir=') else value[2:].removeprefix('=') if value.startswith('-p') and len(value) > 2 else None
        if project: project_directory = Path(project).expanduser().resolve()
    return not project_directory.is_relative_to(ROOT.resolve())


def dispatch(mode, arguments, *, output=None, command=None, input_files=None, environment=None, selected_platform=None):
    if (os.environ.get('_NUXIE_POOL_NESTED') == '1' or os.environ.get('NUXIE_HOMELAB') == '0'
            or os.environ.get('NUXIE_EXECUTION') == 'local' or os.environ.get('NUXIE_CI_RUNNER_POLICY_VERSION') == '2' or '--help' in arguments or '-h' in arguments): return None
    if mode == 'gradle':
        tasks = gradle_tasks(arguments)
        # Gradle permits clean/cl and camel-case clean-task abbreviations.
        if any(task.lower().startswith('clean') or task.lower() in ('c', 'cl', 'cle', 'clea') or any(task.startswith(prefix) and len(task) > len(prefix) and task[len(prefix)].isupper() for prefix in ('c', 'cl', 'cle', 'clea')) for task in tasks): return None
        if caller_gradle_context(arguments): return None
        # These explicitly address the caller's dependency cache or Maven home.
        if '--offline' in arguments or any(task.endswith('ToMavenLocal') for task in tasks): return None
        if (tasks and all(value == 'clean' for value in tasks)) or '--stop' in arguments: return None
    if mode == 'check' and selected_platform in (None, 'all') and arguments in ([], ['--platform', 'all'], ['--platform=all']):
        for phase in CHECK_PHASES:
            print('SDK check phase: ' + phase, file=sys.stderr, flush=True)
            status = dispatch('check', ['--phase', phase], output=output, command=command,
                              input_files=input_files, environment=environment)
            if status is None or status != 0: return status
        return 0
    helper = Path.home() / '.local/share/nuxie-homelab/sdk-task.py'
    configured = (Path.home() / '.config/nuxie/homelab-cluster.json').is_file()
    if not helper.is_file():
        if configured and os.environ.get('NUXIE_HOMELAB') != '0' and os.environ.get('NUXIE_EXECUTION') != 'local':
            raise RuntimeError('Configured pool needs its SDK task client installed')
        return None
    spec = importlib.util.spec_from_file_location('pool_sdk_task', helper)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    platform, requirements = selection(mode, arguments, command, selected_platform)
    names = {name: ROOT / name for name in OUTPUTS}
    if output is not None:
        names['build/pool-prepared'] = Path(output).resolve()
        names.pop('build/bazel-sdk', None)
    frontend = 'scripts/bazel/sdk.py' if mode == 'sdk' else 'scripts/pool.py'
    args = list(arguments) if mode == 'sdk' else [mode, *arguments]
    if output is not None:
        for index, argument in enumerate(args):
            if argument == '--output' and index + 1 < len(args): args[index + 1] = str(Path(output).resolve())
            elif argument.startswith('--output='): args[index] = '--output=' + str(Path(output).resolve())
    if output is not None and not any(a == '--output' or a.startswith('--output=') for a in args):
        args += ['--output', str(output)]
    addon = ROOT / 'examples/sdk-lab/addons'
    if mode == 'check' and addon.is_dir():
        input_files = {'examples/sdk-lab/addons': addon, **(input_files or {})}
    if mode == 'gradle':
        input_files = dict(input_files or {})
        for name in ('.native/maven', 'addons/nuxie/android/bin'):
            if (ROOT / name).is_dir(): input_files[name] = ROOT / name
        if not any(value in ('-p', '--project-dir') or value.startswith('--project-dir=') or (value.startswith('-p') and len(value) > 2) for value in args):
            args += ['--project-dir', str(Path.cwd().resolve())]
        project_directory = Path.cwd().resolve()
        for index, value in enumerate(args):
            if value in ('-p', '--project-dir') and index + 1 < len(args):
                project_directory = Path(args[index + 1]).resolve(); args[index + 1] = str(project_directory)
            elif value.startswith('--project-dir='):
                project_directory = Path(value.split('=',1)[1]).resolve(); args[index] = '--project-dir=' + str(project_directory)
            elif value.startswith('-p') and len(value) > 2:
                project_directory = Path(value[2:].removeprefix('=')).resolve(); args[index] = '--project-dir=' + str(project_directory)
    if mode == 'gradle':
        from urllib.parse import urlsplit, unquote
        value = os.environ.get('NUXIE_ANDROID_MAVEN_REPO')
        if value:
            uri = urlsplit(value)
            if uri.scheme in ('https', 'http'):
                args.append('--nuxie-pool-maven-repository=' + value)
            else:
                selected = Path(unquote(uri.path) if uri.scheme == 'file' else value).expanduser()
                if not selected.is_absolute(): selected = ROOT / selected
                selected = selected.resolve(strict=True)
                input_files = {**(input_files or {}), '.nuxie/sdk-inputs/maven-repository': selected}
                args.append('--nuxie-pool-maven-repository=' + str(selected))
    return module.route(ROOT, args, frontend=frontend, platform=platform,
                        requirements=requirements, outputs=names, input_files=input_files, environment=environment,
                        merge_outputs=[name for name in names if not (SDK == 'react-native' and name == 'dist')])


def main():
    mode, *arguments = sys.argv[1:]
    for value in arguments:
        if value.startswith('--nuxie-pool-maven-repository='):
            os.environ['NUXIE_ANDROID_MAVEN_REPO'] = value.split('=', 1)[1]
    arguments = [value for value in arguments if not value.startswith('--nuxie-pool-maven-repository=')]
    status = dispatch(mode, arguments)
    if status is not None: return status
    if mode == 'gradle':
        command = [str(ROOT / 'gradlew'), *arguments]
        if os.environ.get('_NUXIE_POOL_NESTED') == '1':
            command = [str(ROOT / 'gradlew'), *gradle_worker_arguments(arguments)]
    elif SDK == 'react-native' and mode == 'check':
        # Dependencies belong to the selected host's disposable snapshot.
        subprocess.run(['pnpm', '--ignore-workspace', 'install', '--frozen-lockfile'], cwd=ROOT, check=True)
        command = ['node', 'scripts/check.mjs', *arguments]
    else:
        command = [sys.executable, 'scripts/' + mode + '.py', *arguments]
    return subprocess.run(command, cwd=Path.cwd() if mode == 'gradle' else ROOT, env=dict(os.environ, _NUXIE_POOL_NESTED='1')).returncode


if __name__ == '__main__':
    raise SystemExit(main())
