#!/usr/bin/env python3
"""Check the built host actually embeds an arm64 packet-tunnel extension."""
import argparse
import plistlib
import struct
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--app', type=Path, required=True)
parser.add_argument('--skymuse', action='store_true', help='Require both SkyMuse extensions')
args = parser.parse_args()
host = plistlib.loads((args.app / 'Info.plist').read_bytes())
extensions = list((args.app / 'PlugIns').glob('*.appex'))
if args.skymuse:
    assert {e.stem for e in extensions} == {'SkyMuseTunnel', 'SkydiveActivity'}
    activity = args.app / 'PlugIns/SkydiveActivity.appex'
    widget = plistlib.loads((activity / 'Info.plist').read_bytes())
    assert widget['CFBundleIdentifier'] == host['CFBundleIdentifier'] + '.activity'
    assert widget['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
    extensions.remove(activity)
assert len(extensions) == 1, 'Expected one embedded tunnel extension'
extension = extensions[0]
info = plistlib.loads((extension / 'Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == host['CFBundleIdentifier'] + '.tunnel'
assert info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.networkextension.packet-tunnel'
module = 'SkyMuseTunnel' if args.skymuse else 'CellUseTunnelExtension'
assert info['NSExtension']['NSExtensionPrincipalClass'] == module + '.PacketTunnelProvider'
if args.skymuse:
    for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
        assert host[key] == info[key] == widget[key], f'Inconsistent {key} across SkyMuse bundles'
for bundle, metadata in [(args.app, host), (extension, info)]:
    executable = (bundle / metadata['CFBundleExecutable']).read_bytes()
    assert struct.unpack_from('<II', executable) == (0xFEEDFACF, 0x0100000C), 'Expected arm64 Mach-O'
print('Verified arm64 host + embedded packet-tunnel extension, bundle IDs and principal class.')
