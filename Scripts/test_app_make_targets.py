#!/usr/bin/env python3
"""Exercise Makefile routing with fake tools in disposable projects only."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
MAKE = shutil.which('make')


@unittest.skipUnless(MAKE, 'make is unavailable')
class AppMakeTargetTests(unittest.TestCase):
    def invoke(self, *arguments, failure=None):
        with tempfile.TemporaryDirectory(prefix='app-make-targets-') as temporary:
            project = Path(temporary)
            makefile = (ROOT / 'Makefile').read_text()
            (project / 'Makefile').write_text(makefile)
            binary = project / 'fake-bin'
            binary.mkdir()
            events = project / 'events.jsonl'
            recorder = """import json, os, sys
from pathlib import Path
def record(kind, *args):
    with Path(os.environ['MAKE_TEST_EVENTS']).open('a') as output:
        output.write(json.dumps([kind, *args]) + '\\n')
"""

            def tool(path, body):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('#!' + sys.executable + '\n' + recorder + body)
                path.chmod(0o755)

            tool(binary / 'swift', """args = sys.argv[1:]
if '--show-bin-path' in args:
    print(str(Path.cwd() / 'fake-products'))
else:
    record('swift', *args)
    if os.environ.get('MAKE_TEST_FAILURE') == 'swift':
        sys.exit(7)
""")
            tool(binary / 'git', "record('git', *sys.argv[1:])\n")
            # Every repository script referenced by this Makefile is replaced;
            # no actual packaging, validation, tests or publication can execute.
            for name in set(re.findall(r'Scripts/[A-Za-z0-9_./-]+\.(?:sh|py)', makefile)):
                path = project / name
                product = {'build_local_app.sh': 'AdaptivePlotter',
                           'build_portrait_studio_app.sh': 'PortraitStudio'}.get(path.name)
                if product:
                    body = f"record('package', {product!r}, *sys.argv[1:])\n"
                    body += f"if os.environ.get('MAKE_TEST_FAILURE') == {product!r}: sys.exit(9)\n"
                elif path.name == 'publish_desktop_apps.py':
                    body = "record('publish', *sys.argv[1:])\n"
                    body += "if os.environ.get('MAKE_TEST_FAILURE') == 'publish': sys.exit(10)\n"
                else:
                    body = f"record('script', {path.name!r}, *sys.argv[1:])\n"
                if path.suffix == '.sh':
                    # Make invokes shell scripts explicitly through sh.
                    path.parent.mkdir(parents=True, exist_ok=True)
                    implementation = path.with_suffix('.stub.py')
                    tool(implementation, body)
                    path.write_text('#!/bin/sh\nexec "' + sys.executable + '" "' + str(implementation) + '" "$@"\n')
                    path.chmod(0o755)
                else:
                    tool(path, body)
            interpreter = project / '.VE/bin/python'
            interpreter.parent.mkdir(parents=True)
            interpreter.symlink_to(sys.executable)
            environment = dict(os.environ)
            for variable in ('MAKEFLAGS', 'MFLAGS', 'MAKELEVEL', 'APP_CONFIGURATION', 'SWIFT_FLAGS'):
                environment.pop(variable, None)
            environment.update(PATH=str(binary) + os.pathsep + environment.get('PATH', ''),
                               MAKE_TEST_EVENTS=str(events), MAKE_TEST_FAILURE=failure or '')
            result = subprocess.run([MAKE, '--no-print-directory', *arguments], cwd=project,
                                    env=environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    timeout=30)
            recorded = [json.loads(line) for line in events.read_text().splitlines()] if events.exists() else []
            return result, recorded

    def assert_paired_release(self, *arguments):
        result, events = self.invoke(*arguments)
        self.assertEqual(result.returncode, 0, result.stdout)
        packages = [event for event in events if event[0] == 'package']
        self.assertCountEqual(packages, [['package', 'AdaptivePlotter', 'release'],
                                        ['package', 'PortraitStudio', 'release']], events)
        published = [index for index, event in enumerate(events) if event[0] == 'publish']
        self.assertEqual(len(published), 1, events)
        self.assertTrue(all(index < published[0] for index, event in enumerate(events) if event[0] == 'package'), events)
        for event in events:
            if event[:2] == ['swift', 'build']:
                self.assertTrue(any(event[i] in ('-c', '--configuration') and event[i + 1] == 'release'
                                    for i in range(1, len(event) - 1)), event)

    def test_normal_app_targets_publish_complete_release_pair(self):
        for target in ('app', 'portrait-studio-app'):
            for configuration in ((), ('APP_CONFIGURATION=release',)):
                with self.subTest(target=target, configuration=configuration):
                    self.assert_paired_release(target, *configuration)

    def test_both_normal_app_targets_build_and_publish_once(self):
        for configuration in ((), ('APP_CONFIGURATION=release',)):
            with self.subTest(configuration=configuration):
                self.assert_paired_release('app', 'portrait-studio-app', *configuration)

    def test_explicit_debug_isolates_requested_product(self):
        for target, product in (('app', 'AdaptivePlotter'), ('portrait-studio-app', 'PortraitStudio')):
            with self.subTest(target=target):
                result, events = self.invoke(target, 'APP_CONFIGURATION=debug')
                self.assertEqual(result.returncode, 0, result.stdout)
                self.assertEqual([event for event in events if event[0] == 'package'],
                                 [['package', product, 'debug']], events)
                self.assertFalse(any(event[0] == 'publish' for event in events), events)

    def test_build_only_and_validation_targets_never_publish(self):
        for target in ('release-build', 'validate-app', 'validate-portrait-studio-app', 'quick-test', 'check'):
            for configuration in ((), ('APP_CONFIGURATION=release',)):
                with self.subTest(target=target, configuration=configuration):
                    result, events = self.invoke(target, *configuration)
                    self.assertEqual(result.returncode, 0, result.stdout)
                    self.assertFalse(any(event[0] == 'publish' for event in events), events)

    def test_blocked_publication_fails_the_app_request(self):
        for target in ('app', 'portrait-studio-app'):
            with self.subTest(target=target):
                result, events = self.invoke(target, failure='publish')
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(sum(event[0] == 'publish' for event in events), 1, events)

    def test_failed_compilation_or_packaging_never_publishes(self):
        for target in ('app', 'portrait-studio-app'):
            for failure in ('swift', 'AdaptivePlotter', 'PortraitStudio'):
                with self.subTest(target=target, failure=failure):
                    result, events = self.invoke(target, failure=failure)
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertFalse(any(event[0] == 'publish' for event in events), events)


if __name__ == '__main__':
    unittest.main()
