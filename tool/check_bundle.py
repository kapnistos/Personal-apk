"""Checks an Android app bundle the way Google Play will, so a refusal shows up in CI and not at the upload.

python3 tool/check_bundle.py Ember.aab <merged AndroidManifest.xml> <expected version code>
"""
import re
import struct
import sys
import zipfile

# Everything Ember asks for, its plugins included. A new one needs a reason, an answer in Play Console and a line here.
PERMISSIONS = {
    'INTERNET', 'USE_BIOMETRIC', 'USE_FINGERPRINT', 'READ_CALENDAR', 'WRITE_CALENDAR', 'ACCESS_COARSE_LOCATION',
    'RECORD_AUDIO', 'USE_EXACT_ALARM', 'SCHEDULE_EXACT_ALARM', 'POST_NOTIFICATIONS', 'RECEIVE_BOOT_COMPLETED',
    'BLUETOOTH', 'BLUETOOTH_CONNECT', 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_CONNECTED_DEVICE',
    'FOREGROUND_SERVICE_DATA_SYNC', 'WAKE_LOCK', 'VIBRATE', 'ACCESS_NETWORK_STATE',
}
TARGET = 36
PAGE = 16 * 1024
DEX_LIMIT = 10 * 1000 * 1000


def load_alignment(elf):
    """The smallest alignment of the parts of a 64-bit library that are loaded into memory."""
    assert elf[:4] == b'\x7fELF' and elf[4] == 2 and elf[5] == 1, 'not a 64-bit library'
    start, = struct.unpack_from('<Q', elf, 0x20)
    size, count = struct.unpack_from('<HH', elf, 0x36)
    parts = [start + i * size for i in range(count)]
    return min(struct.unpack_from('<Q', elf, p + 0x30)[0] for p in parts if struct.unpack_from('<I', elf, p)[0] == 1)


def problems(bundle, manifest, code):
    out = []

    def value(name):
        found = re.search(r'android:%s="([^"]*)"' % name, manifest)
        return found and found[1]

    if value('versionCode') != str(code):
        out.append(f'version code {value("versionCode")}, expected {code}')
    if int(value('targetSdkVersion') or 0) < TARGET:
        out.append(f'targets Android API {value("targetSdkVersion")}, Google Play asks for {TARGET}')
    if value('debuggable') == 'true':
        out.append('is debuggable')
    if value('usesCleartextTraffic') != 'false':
        out.append('allows unencrypted pages')
    asked = set(re.findall(r'<uses-permission(?:-sdk-23)?\s[^>]*?android:name="android\.permission\.([^"]+)"', manifest))
    print('Permissions:', ', '.join(sorted(asked)))
    if asked - PERMISSIONS:
        out.append(f'asks for something new: {", ".join(sorted(asked - PERMISSIONS))}')
    with zipfile.ZipFile(bundle) as z:
        names = z.namelist()
        dex = sum(z.getinfo(n).file_size for n in names if n.endswith('.dex'))
        print(f'Java code: {dex / 1e6:.1f} MB')
        if dex > DEX_LIMIT:
            print('::warning::Over 10 MB of Java code: from 15 February 2027 Google Play wants it shrunk by at least 25%.')
        libs = [n for n in names if n.endswith('.so') and ('/arm64-v8a/' in n or '/x86_64/' in n) and n.startswith('base/lib/')]
        if not any('/arm64-v8a/' in n for n in libs):
            out.append('has no libraries for 64-bit phones')
        for n in libs:
            if load_alignment(z.read(n)) < PAGE:
                out.append(f'{n} does not work with 16 KB memory pages')
        print(f'{len(libs)} 64-bit libraries')
    return out


if __name__ == '__main__':
    with open(sys.argv[2], encoding='utf-8') as f:
        found = problems(sys.argv[1], f.read(), int(sys.argv[3]))
    for p in found:
        print(f'::error::The bundle {p}.')
    sys.exit(1 if found else 0)
