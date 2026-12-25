"""Checks an Android app bundle the way Google Play will, so a refusal shows up in CI and not at the upload.

python3 tool/check_bundle.py Ember.aab <merged AndroidManifest.xml> <expected version code> [--without airpods,banks]

--without names what this bundle was built without (lib/core/build_switches.dart): nothing of it may be left.
"""
import re
import struct
import sys
import zipfile

# Everything Ember asks for, its plugins included. A new one needs a reason, an answer in Play Console and a line here.
PERMISSIONS = {
    'INTERNET', 'USE_BIOMETRIC', 'USE_FINGERPRINT', 'READ_CALENDAR', 'WRITE_CALENDAR', 'ACCESS_COARSE_LOCATION',
    'RECORD_AUDIO', 'USE_EXACT_ALARM', 'SCHEDULE_EXACT_ALARM', 'POST_NOTIFICATIONS', 'RECEIVE_BOOT_COMPLETED',
    'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_DATA_SYNC', 'WAKE_LOCK', 'VIBRATE', 'ACCESS_NETWORK_STATE',
}

# The parts Ember can be built without: the permissions they need, what the manifest says for them, and words that are in
# the compiled code (Java and Dart) only when they are there.
PARTS = {
    'airpods': (
        {'BLUETOOTH', 'BLUETOOTH_CONNECT', 'FOREGROUND_SERVICE_CONNECTED_DEVICE'},
        ['AirPods', 'connectedDevice', 'android.hardware.bluetooth'],
        [b'ember/airpods', b'AirPods'],
    ),
    'banks': (set(), ['eb-callback'], [b'api.enablebanking.com', b'trading212.com']),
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


def problems(bundle, manifest, code, without=()):
    out = []
    manifest = re.sub(r'<!--.*?-->', '', manifest, flags=re.S)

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
    allowed = PERMISSIONS.union(*(PARTS[p][0] for p in PARTS if p not in without))
    if asked - allowed:
        out.append(f'asks for something new: {", ".join(sorted(asked - allowed))}')
    for part in without:
        out += [f'still has "{word}" ({part}) in its manifest' for word in PARTS[part][1] if word in manifest]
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
        code_files = [n for n in names if n.endswith('.dex') or n.endswith('/libapp.so')]
        if not any(n.endswith('/libapp.so') for n in code_files):
            out.append('has no Dart code')
        left = {word for n in code_files for data in [z.read(n)] for p in PARTS for word in PARTS[p][2] if word in data}
        for part, (_, _, words) in PARTS.items():
            if part in without:
                out += [f'still has "{w.decode()}" ({part}) in its code' for w in words if w in left]
            elif not left.issuperset(words):
                # Then the check above looks for the wrong words, and would miss it in a bundle without it.
                out.append(f'should have {part}, but its code was not found')
    return out


if __name__ == '__main__':
    parts = [p for p in sys.argv[5].split(',') if p] if len(sys.argv) > 5 and sys.argv[4] == '--without' else []
    with open(sys.argv[2], encoding='utf-8') as f:
        found = problems(sys.argv[1], f.read(), int(sys.argv[3]), parts)
    for p in found:
        print(f'::error::The bundle {p}.')
    sys.exit(1 if found else 0)
