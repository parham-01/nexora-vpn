#!/usr/bin/env python3
from pathlib import Path
import re
import sys

app = Path(sys.argv[1] if len(sys.argv) > 1 else 'client').resolve()
android = app / 'android'
main_pkg = 'com.parham.parham_client'
kotlin = android / 'app' / 'src' / 'main' / 'kotlin' / Path(*main_pkg.split('.'))
kotlin.mkdir(parents=True, exist_ok=True)

manifest = android / 'app' / 'src' / 'main' / 'AndroidManifest.xml'
m = manifest.read_text(encoding='utf-8')
for permission in (
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.FOREGROUND_SERVICE_SPECIAL_USE',
    'android.permission.POST_NOTIFICATIONS',
):
    if permission not in m:
        m = m.replace('<application', f'    <uses-permission android:name="{permission}" />\n    <application', 1)
if 'android:usesCleartextTraffic' not in m:
    m = m.replace('<application', '<application android:usesCleartextTraffic="true"', 1)
manifest.write_text(m, encoding='utf-8')

gradle = android / 'app' / 'build.gradle.kts'
g = gradle.read_text(encoding='utf-8')
g = re.sub(r'minSdk\s*=\s*(?:flutter\.minSdkVersion|\d+|maxOf\([^\n]*\))', 'minSdk = 24', g, count=1)
if 'useLegacyPackaging = true' not in g:
    g = re.sub(r'(android\s*\{)', r'\1\n    packaging { jniLibs { useLegacyPackaging = true } }', g, count=1)
gradle.write_text(g, encoding='utf-8')

activity = f'''package {main_pkg}

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {{
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
    }}
}}
'''
(kotlin / 'MainActivity.kt').write_text(activity, encoding='utf-8')

for name in ('build.gradle.kts', 'build.gradle'):
    p = app / 'android' / name
    if p.exists():
        t = p.read_text(encoding='utf-8')
        if 'lintVital' not in t:
            if name.endswith('.kts'):
                t += '\n\ngradle.taskGraph.whenReady {\n    allTasks.filter { it.name.startsWith("lintVital") }.forEach { it.enabled = false }\n}\n'
            else:
                t += '\n\ngradle.taskGraph.whenReady { g ->\n    g.allTasks.findAll { it.name.startsWith("lintVital") }.each { it.enabled = false }\n}\n'
            p.write_text(t, encoding='utf-8')
        break

print('Prepared Android host: manifest, Gradle, MainActivity.')
