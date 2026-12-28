#!/usr/bin/env python3
"""Validate a generic unsigned release IPA and write checksums/build metadata."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import stat
import struct
import zipfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--artifact', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--version', help='Check the app version against this release version')
parser.add_argument('--source-revision', help='Source commit used to build this IPA, if known')
parser.add_argument('--ci-run', help='URL of the successful build workflow, if built on CI')
args = parser.parse_args()
prefix = 'Payload/CellUseDemo.app/'
bundle_id = 'com.example.inky'


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def check_binary(archive, path):
    data = archive.read(prefix + path)
    # WebRTC ships as a universal Mach-O container with one arm64 slice.
    offset = 0
    if data[:4] == bytes.fromhex('cafebabe'):
        count, cpu, _, offset = struct.unpack_from('>4I', data, 4)
        require(count == 1 and cpu == 0x0100000C, f'Expected one arm64 slice in {path}')
    require(data[offset:offset+8] == bytes.fromhex('cffaedfe0c000001'), f'Expected arm64 Mach-O in {path}')


with zipfile.ZipFile(args.artifact) as archive:
    require(archive.testzip() is None, 'Archive integrity check failed')
    names = archive.namelist()
    require(len(names) == len(set(names)), 'Duplicate archive entries')
    for item in archive.infolist():
        path = Path(item.filename)
        require('_CodeSignature' not in path.parts and path.suffix.lower() not in ('.mobileprovision', '.shortcut')
                and not stat.S_ISLNK(item.external_attr >> 16), 'Exclude signing material, shortcuts and symlinks')
    info = plistlib.loads(archive.read(prefix + 'Info.plist'))
    version = info['CFBundleShortVersionString']
    require(not args.version or args.version == version, 'App version does not match release version')
    require(info['CFBundleIdentifier'] == bundle_id and info['CFBundleDisplayName'] == 'Inky', 'Expected generic Inky app')
    require(not info.get('SkyPhoneMixpanelToken') and not info.get('SkyPhoneReviewCode'), 'Remove local app settings')
    require(info['BGTaskSchedulerPermittedIdentifiers'] == [bundle_id + '.probe.*'], 'Unexpected background task ID')
    check_binary(archive, info['CFBundleExecutable'])
    check_binary(archive, 'Frameworks/WebRTC.framework/WebRTC')
    for name, suffix, point in [
        ('SkyMuseTunnel', '.tunnel', 'com.apple.networkextension.packet-tunnel'),
        ('SkydiveActivity', '.activity', 'com.apple.widgetkit-extension'),
    ]:
        folder = f'PlugIns/{name}.appex/'
        ext = plistlib.loads(archive.read(prefix + folder + 'Info.plist'))
        require(ext['CFBundleIdentifier'] == bundle_id + suffix, f'Wrong bundle ID for {name}')
        require(ext['NSExtension']['NSExtensionPointIdentifier'] == point, f'Wrong extension point for {name}')
        for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
            require(ext[key] == info[key], f'Mismatched {key} for {name}')
        check_binary(archive, folder + ext['CFBundleExecutable'])
    for name in ['LICENSE', 'NOTICE', 'THIRD_PARTY_NOTICES.md', 'DeviceHub-MIT.txt', 'SkyVoice.txt']:
        require(archive.read(prefix + name), f'Missing attribution: {name}')
    require(archive.read(prefix + 'webpki-roots-CDLA.txt') == (root / 'Licenses/webpki-roots-CDLA.txt').read_bytes(),
            'Unexpected webpki-roots license')
    require(any(n.startswith(prefix + 'Licenses/') and not n.endswith('/') for n in names), 'Missing transitive licenses')

args.output.mkdir(parents=True, exist_ok=True)
digest = hashlib.sha256(args.artifact.read_bytes()).hexdigest()
dependency = json.loads((root / 'dependencies.json').read_text())['deviceHub']
metadata = {
    'package': 'Inky', 'version': version, 'sourceRevision': args.source_revision,
    'ciRun': args.ci_run, 'artifact': args.artifact.name, 'sha256': digest,
    'appBuild': info['CFBundleVersion'], 'appVersion': info['CFBundleShortVersionString'],
    'minimumOSVersion': info['MinimumOSVersion'], 'architecture': 'arm64',
    'signing': 'unsigned', 'agentAPIVersion': 1,
    'deviceHubRevision': dependency['revision'],
    'nativePatchSHA256': dependency['probePatch']['sha256'],
}
(args.output / 'build-info.json').write_text(json.dumps(metadata, indent=2) + '\n', encoding='utf-8')
metadata_digest = hashlib.sha256((args.output / 'build-info.json').read_bytes()).hexdigest()
(args.output / 'SHA256SUMS').write_text(
    f'{digest}  {args.artifact.name}\n{metadata_digest}  build-info.json\n', encoding='utf-8')
print(json.dumps(metadata, indent=2))
