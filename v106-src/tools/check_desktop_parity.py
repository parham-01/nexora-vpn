#!/usr/bin/env python3
"""Fails the desktop build early if vpn_android_stub.dart lacks something the app uses.

Desktop builds (Windows / Linux / macOS) replace vpn_android.dart with vpn_android_stub.dart.
Any public member that exists in the real class (or is used by the app) but not in the stub
would otherwise only show up as a compile error late in the build.
"""
import re, sys, pathlib

lib = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else 'client/lib')
real = (lib / 'vpn_android.dart').read_text(encoding='utf-8')
stub = (lib / 'vpn_android_stub.dart').read_text(encoding='utf-8')

MEMBER = re.compile(r'^  (?:static\s+)?(?:Future<[^>]*>|Future|bool|int|String\??|void|Map<[^>]*>|List<[^>]*>)\s+(?:get\s+)?([A-Za-z]\w*)\s*(?:\(|=>|\{|=|;)', re.M)

def members(src):
    return {m for m in MEMBER.findall(src) if not m.startswith('_')}

rm, sm = members(real), members(stub)

used = set()
for f in lib.glob('*.dart'):
    if f.name in ('vpn_android.dart', 'vpn_android_stub.dart'):
        continue
    t = f.read_text(encoding='utf-8')
    used |= set(re.findall(r'AndroidVpn\.([A-Za-z]\w*)', t))
    if re.search(r'\bAndroidVpn\s+(_android)\b', t):
        used |= set(re.findall(r'\b_android\.([A-Za-z]\w*)', t))

missing_real = sorted(rm - sm)
missing_used = sorted(u for u in used if u not in sm)
if missing_real or missing_used:
    print('STUB PARITY ERROR')
    if missing_real: print(' in real class but not in stub:', ', '.join(missing_real))
    if missing_used: print(' used by the app but not in stub:', ', '.join(missing_used))
    sys.exit(1)
print('stub parity OK:', ', '.join(sorted(sm)))
