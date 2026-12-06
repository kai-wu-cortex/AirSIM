#!/usr/bin/env python3
"""Inspect a built .app or .xcarchive; never changes an artifact or submits it."""
import argparse
import hashlib
import json
import plistlib
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('artifact', type=Path)
parser.add_argument('--build', required=True)
parser.add_argument('--distribution', action='store_true')
parser.add_argument('--channel', choices=('appstore', 'sideload'))
args = parser.parse_args()
if args.distribution and args.channel == 'sideload':
    parser.error('--distribution requires the appstore channel')
app = args.artifact
if app.suffix == '.xcarchive':
    apps = list((app/'Products/Applications').glob('*.app'))
    assert len(apps) == 1, 'Expected one root app'
    app = apps[0]
expected = {
    '.': {'UserDefaults': {'CA92.1', '1C8F.1'}, 'SystemBootTime': {'35F9.1'}},
    'PlugIns/AirSIMLiveActivityExtension.appex': {'UserDefaults': {'CA92.1', '1C8F.1'}},
    'PlugIns/AirSIMNotificationService.appex': {},
    'Watch/AirSIMWatchApp.app': {'UserDefaults': {'CA92.1'}},
}
report = []
versions = set()
for rel, categories in expected.items():
    bundle = app/rel
    info = plistlib.loads((bundle/'Info.plist').read_bytes())
    assert info['CFBundleVersion'] == args.build, (rel, 'Build mismatch')
    versions.add(info['CFBundleShortVersionString'])
    manifest = bundle/'PrivacyInfo.xcprivacy'
    payload = manifest.read_bytes()
    data = plistlib.loads(payload)
    assert data['NSPrivacyTracking'] is False, rel
    declared = {x['NSPrivacyAccessedAPIType'].removeprefix('NSPrivacyAccessedAPICategory'):
                set(x['NSPrivacyAccessedAPITypeReasons']) for x in data['NSPrivacyAccessedAPITypes']}
    assert declared == categories, (rel, declared)
    assert (bundle/info['CFBundleExecutable']).is_file(), rel
    report.append({'bundle': rel, 'build': args.build, 'manifest_sha256': hashlib.sha256(payload).hexdigest(),
                   'reasons': {k: sorted(v) for k, v in declared.items()}})
assert len(versions) == 1, 'Marketing version mismatch'
main = plistlib.loads((app/'Info.plist').read_bytes())
expected_channel = args.channel or ('appstore' if args.distribution else None)
if expected_channel:
    assert main.get('AirSIMDistributionChannel') == expected_channel, 'Distribution channel mismatch'
if args.distribution:
    assert main.get('AirSIMDistributionChannel') == 'appstore', 'Archive must use the App Store channel'
    assert (app/'AirSIM-Licenses.txt').is_file(), 'License notice missing'
print(json.dumps({'artifact': str(args.artifact), 'bundles': report, 'passed': True,
                  'limitations': 'Does not certify signing, approval, privacy answers or real-device functionality.'},
                 ensure_ascii=False, indent=2))
