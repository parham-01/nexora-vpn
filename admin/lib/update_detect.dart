// تشخیص خودکار نوع فایل آپدیت: اندروید (APK) / ویندوز / مک / لینوکس + معماری (۶۴ بیت یا ۳۲ بیت).
// تشخیص دو لایه دارد: ۱) از روی نام فایل  ۲) برای فایل محلی، از روی محتوای فایل (magic bytes).
// اگر محتوا با نام فرق داشته باشد، محتوا برنده است.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

enum UpPlat { android, windows, macos, linux, unknown }

extension UpPlatX on UpPlat {
  String get label {
    switch (this) {
      case UpPlat.android:
        return 'اندروید (APK)';
      case UpPlat.windows:
        return 'ویندوز';
      case UpPlat.macos:
        return 'مک';
      case UpPlat.linux:
        return 'لینوکس';
      case UpPlat.unknown:
        return 'نامشخص';
    }
  }

  String get short {
    switch (this) {
      case UpPlat.android:
        return 'APK';
      case UpPlat.windows:
        return 'Windows';
      case UpPlat.macos:
        return 'macOS';
      case UpPlat.linux:
        return 'Linux';
      case UpPlat.unknown:
        return '?';
    }
  }
}

UpPlat upPlatFromKey(String k) {
  for (final p in UpPlat.values) {
    if (p.name == k) return p;
  }
  return UpPlat.unknown;
}

const List<String> kUpArchs = ['x64', 'arm64', 'x86', 'arm32', 'universal'];

String upArchLabel(String arch) {
  switch (arch) {
    case 'x64':
      return '۶۴ بیت (x64)';
    case 'arm64':
      return '۶۴ بیت (ARM64)';
    case 'x86':
      return '۳۲ بیت (x86)';
    case 'arm32':
      return '۳۲ بیت (ARM)';
    case 'universal':
      return 'همه‌ی معماری‌ها';
    default:
      return 'معماری نامشخص';
  }
}

int upBitsOf(String arch) {
  if (arch == 'x64' || arch == 'arm64') return 64;
  if (arch == 'x86' || arch == 'arm32') return 32;
  return 0;
}

class UpKind {
  final UpPlat plat;
  final String arch; // x64 | arm64 | x86 | arm32 | universal | unknown
  final bool installer; // نصب‌کننده (exe/msi/dmg/pkg/apk/deb/rpm) نه نسخه‌ی پرتابل
  final bool admin; // فایل اپ ادمین؛ هرگز برای کاربران فرستاده نمی‌شود
  final bool guessed; // معماری یا سیستم‌عامل حدس زده شده، نه قطعی
  final bool fromBytes; // از محتوای فایل تأیید شده
  const UpKind(this.plat, this.arch, {this.installer = false, this.admin = false, this.guessed = false, this.fromBytes = false});

  int get bits => upBitsOf(arch);
  bool get usable => plat != UpPlat.unknown && !admin;

  UpKind copy({UpPlat? plat, String? arch, bool? installer, bool? admin, bool? guessed, bool? fromBytes}) => UpKind(
        plat ?? this.plat,
        arch ?? this.arch,
        installer: installer ?? this.installer,
        admin: admin ?? this.admin,
        guessed: guessed ?? this.guessed,
        fromBytes: fromBytes ?? this.fromBytes,
      );
}

final RegExp _winRe = RegExp(r'(?<![a-z])win(dows)?(?![a-z])');
final RegExp _macRe = RegExp(r'(?<![a-z])(macos|mac|osx|darwin|apple)(?![a-z])');
final RegExp _linuxRe = RegExp(r'(?<![a-z])linux(?![a-z])');
final RegExp _setupRe = RegExp(r'setup|install');

String _archFromName(String n) {
  if (RegExp(r'arm64|aarch64').hasMatch(n)) return 'arm64';
  if (RegExp(r'armeabi|armv7|armhf|(?<![a-z0-9])arm32(?![a-z0-9])|(?<![a-z0-9])arm(?![a-z0-9])').hasMatch(n)) return 'arm32';
  if (RegExp(r'x86[_-]?64|amd64|(?<![a-z0-9])x64(?![a-z0-9])|win64|64[-_ ]?bit|[-_]64(?![a-z0-9])').hasMatch(n)) return 'x64';
  if (RegExp(r'(?<![a-z0-9])(x86|i[3-6]86|ia32|win32)(?![a-z0-9])|32[-_ ]?bit').hasMatch(n)) return 'x86';
  if (RegExp(r'universal|(?<![a-z])fat(?![a-z])').hasMatch(n)) return 'universal';
  return 'unknown';
}

/// فقط از روی نام فایل (یا نام انتهای لینک).
UpKind classifyName(String fileName) {
  final n = fileName.toLowerCase();
  final admin = n.contains('admin');
  final tar = n.endsWith('.tar.gz') || n.endsWith('.tgz') || n.endsWith('.tar.xz') || n.endsWith('.tar.bz2');
  var plat = UpPlat.unknown;
  var installer = false;
  if (n.endsWith('.apk')) {
    plat = UpPlat.android;
    installer = true;
  } else if (n.endsWith('.exe') || n.endsWith('.msi') || n.endsWith('.msix')) {
    plat = UpPlat.windows;
    installer = n.endsWith('.msi') || n.endsWith('.msix') || _setupRe.hasMatch(n);
  } else if (n.endsWith('.dmg') || n.endsWith('.pkg')) {
    plat = UpPlat.macos;
    installer = true;
  } else if (n.endsWith('.deb') || n.endsWith('.rpm') || n.endsWith('.appimage') || n.endsWith('.snap') || n.endsWith('.flatpak')) {
    plat = UpPlat.linux;
    installer = !n.endsWith('.appimage');
  } else if (n.endsWith('.zip') || tar) {
    if (_winRe.hasMatch(n)) {
      plat = UpPlat.windows;
    } else if (_macRe.hasMatch(n)) {
      plat = UpPlat.macos;
    } else if (_linuxRe.hasMatch(n)) {
      plat = UpPlat.linux;
    }
  }
  return _withGuess(UpKind(plat, _archFromName(n), installer: installer, admin: admin));
}

/// وقتی معماری از نام معلوم نیست، پیش‌فرض منطقی می‌گذارد و علامت «حدس» می‌زند.
UpKind _withGuess(UpKind k) {
  if (k.arch != 'unknown' || k.plat == UpPlat.unknown) return k;
  switch (k.plat) {
    case UpPlat.android:
    case UpPlat.macos:
      return k.copy(arch: 'universal', guessed: true);
    case UpPlat.windows:
    case UpPlat.linux:
      return k.copy(arch: 'x64', guessed: true);
    case UpPlat.unknown:
      return k;
  }
}

bool _startsWith(Uint8List b, List<int> m) {
  if (b.length < m.length) return false;
  for (var i = 0; i < m.length; i++) {
    if (b[i] != m[i]) return false;
  }
  return true;
}

bool _contains(Uint8List b, String s, {int from = 0}) {
  final p = ascii.encode(s);
  if (p.isEmpty) return false;
  final end = b.length - p.length;
  for (var i = from < 0 ? 0 : from; i <= end; i++) {
    if (b[i] != p[0]) continue;
    var ok = true;
    for (var j = 1; j < p.length; j++) {
      if (b[i + j] != p[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

/// نام را با محتوای فایل (ابتدا و انتهای فایل) تصحیح می‌کند.
/// نکته: نصب‌کننده‌ی Inno Setup حتی برای برنامه‌ی ۶۴ بیتی یک stub قدیمی دارد؛ پس برای نصب‌کننده‌ها معماری PE معتبر نیست و نام فایل مقدم است.
UpKind refineByBytes(String fileName, UpKind byName, Uint8List head, Uint8List tail) {
  final n = fileName.toLowerCase();
  int u16(int o) => head[o] | (head[o + 1] << 8);
  int u32(int o) => head[o] | (head[o + 1] << 8) | (head[o + 2] << 16) | (head[o + 3] << 24);
  final nameArch = _archFromName(n);

  // ---- ویندوز: PE (MZ)
  if (_startsWith(head, [0x4D, 0x5A])) {
    var arch = nameArch;
    final isInstaller = _setupRe.hasMatch(n);
    if (arch == 'unknown' && !isInstaller && head.length >= 0x40) {
      final pe = u32(0x3C);
      if (pe > 0 && pe + 6 <= head.length && head[pe] == 0x50 && head[pe + 1] == 0x45) {
        final m = u16(pe + 4);
        if (m == 0x8664) {
          arch = 'x64';
        } else if (m == 0xAA64) {
          arch = 'arm64';
        } else if (m == 0x014C) {
          arch = 'x86';
        }
      }
    }
    return _withGuess(UpKind(UpPlat.windows, arch, installer: isInstaller || n.endsWith('.msi'), admin: byName.admin, fromBytes: true));
  }
  // ---- ویندوز: MSI (OLE)
  if (_startsWith(head, [0xD0, 0xCF, 0x11, 0xE0])) {
    return _withGuess(UpKind(UpPlat.windows, nameArch, installer: true, admin: byName.admin, fromBytes: true));
  }
  // ---- لینوکس: ELF
  if (_startsWith(head, [0x7F, 0x45, 0x4C, 0x46])) {
    var arch = nameArch;
    if (arch == 'unknown' && head.length > 20) {
      final m = u16(18);
      if (m == 0x3E) {
        arch = 'x64';
      } else if (m == 0xB7) {
        arch = 'arm64';
      } else if (m == 0x28) {
        arch = 'arm32';
      } else if (m == 0x03) {
        arch = 'x86';
      }
    }
    return _withGuess(UpKind(UpPlat.linux, arch, admin: byName.admin, fromBytes: true));
  }
  // ---- لینوکس: deb (ar) و rpm
  if (_startsWith(head, ascii.encode('!<arch>\n')) && _contains(head, 'debian-binary')) {
    return _withGuess(UpKind(UpPlat.linux, nameArch, installer: true, admin: byName.admin, fromBytes: true));
  }
  if (_startsWith(head, [0xED, 0xAB, 0xEE, 0xDB])) {
    return _withGuess(UpKind(UpPlat.linux, nameArch, installer: true, admin: byName.admin, fromBytes: true));
  }
  // ---- مک: Mach-O و fat
  if (_startsWith(head, [0xCF, 0xFA, 0xED, 0xFE]) && head.length >= 8) {
    final cpu = u32(4);
    final arch = cpu == 0x01000007 ? 'x64' : (cpu == 0x0100000C ? 'arm64' : nameArch);
    return _withGuess(UpKind(UpPlat.macos, arch, admin: byName.admin, fromBytes: true));
  }
  if (_startsWith(head, [0xCA, 0xFE, 0xBA, 0xBE]) && (n.contains('mac') || n.contains('darwin') || n.contains('osx'))) {
    return UpKind(UpPlat.macos, 'universal', admin: byName.admin, fromBytes: true);
  }
  // ---- مک: pkg (xar) و dmg (trailer «koly»)
  if (_startsWith(head, ascii.encode('xar!'))) {
    return _withGuess(UpKind(UpPlat.macos, nameArch, installer: true, admin: byName.admin, fromBytes: true));
  }
  if (_contains(tail, 'koly', from: tail.length - 512)) {
    return _withGuess(UpKind(UpPlat.macos, nameArch, installer: true, admin: byName.admin, fromBytes: true));
  }
  // ---- اندروید: APK = zip با AndroidManifest.xml + classes*.dex (فهرست فایل‌ها انتهای zip است)
  if (_startsWith(head, [0x50, 0x4B, 0x03, 0x04]) && _contains(tail, 'AndroidManifest.xml') && _contains(tail, '.dex')) {
    final abis = <String>[
      if (_contains(tail, 'lib/arm64-v8a/')) 'arm64',
      if (_contains(tail, 'lib/armeabi-v7a/')) 'arm32',
      if (_contains(tail, 'lib/x86_64/')) 'x64',
      if (_contains(tail, 'lib/x86/')) 'x86',
    ];
    String arch;
    if (abis.length == 1) {
      arch = abis.first;
    } else if (abis.length > 1) {
      arch = 'universal';
    } else {
      arch = nameArch;
    }
    return _withGuess(UpKind(UpPlat.android, arch, installer: true, admin: byName.admin, fromBytes: true));
  }
  // zip / tar.gz عادی: فقط نام تعیین‌کننده است
  return byName;
}

/// فایل محلی: نام + محتوا
Future<UpKind> detectLocalFile(String path) async {
  final name = path.split(RegExp(r'[\\/]')).last;
  final byName = classifyName(name);
  final f = File(path);
  final len = await f.length();
  if (len <= 0) return byName;
  final raf = await f.open();
  try {
    final headLen = len < 4096 ? len : 4096;
    final head = await raf.read(headLen);
    final tailLen = len < 4 * 1024 * 1024 ? len : 4 * 1024 * 1024;
    await raf.setPosition(len - tailLen);
    final tail = await raf.read(tailLen);
    return refineByBytes(name, byName, head, tail);
  } finally {
    await raf.close();
  }
}

/// نام استاندارد فایل؛ همان الگویی که ورک‌فلو (build.yml) و اپ کاربر می‌شناسند.
String canonicalName(UpKind k, String original) {
  final n = original.toLowerCase();
  final tar = n.endsWith('.tar.gz') || n.endsWith('.tgz');
  String ext;
  if (tar) {
    ext = '.tar.gz';
  } else if (n.endsWith('.tar.xz')) {
    ext = '.tar.xz';
  } else if (n.endsWith('.tar.bz2')) {
    ext = '.tar.bz2';
  } else {
    final i = n.lastIndexOf('.');
    ext = i > 0 && n.length - i <= 9 ? n.substring(i) : '';
  }
  switch (k.plat) {
    case UpPlat.android:
      {
      const abi = {'arm64': 'arm64-v8a', 'arm32': 'armeabi-v7a', 'x64': 'x86_64', 'x86': 'x86', 'universal': 'universal'};
      return 'NEXORA-VPN-Android-${abi[k.arch] ?? 'universal'}.apk';
      }
    case UpPlat.windows:
      {
      final a = k.arch == 'unknown' || k.arch == 'universal' ? 'x64' : k.arch;
      return k.installer && ext == '.exe' ? 'NEXORA-VPN-Windows-Setup-$a.exe' : 'NEXORA-VPN-Windows-$a${k.installer ? '-setup' : ''}$ext';
      }
    case UpPlat.macos:
      {
      final a = (k.arch == 'universal' || k.arch == 'unknown') ? '' : '-${k.arch}';
      return 'NEXORA-VPN-macOS$a$ext';
      }
    case UpPlat.linux:
      {
      final a = k.arch == 'arm64' ? 'arm64' : (k.arch == 'x64' || k.arch == 'universal' || k.arch == 'unknown' ? 'amd64' : k.arch);
      return 'NEXORA-VPN-Linux-$a$ext';
      }
    case UpPlat.unknown:
      return original;
  }
}

// ---------------------------------------------------------------------------
// لینک ورودی: مخزن گیت‌هاب / صفحه‌ی ریلیز / لینک دانلود ریلیز / لینک مستقیم فایل
// ---------------------------------------------------------------------------
class LinkRef {
  final bool github;
  final String repo; // owner/repo
  final String tag; // خالی = آخرین ریلیز
  final String file; // اگر لینک دانلود یک فایل بود، نام همان فایل
  final String url; // لینک مستقیم (فقط وقتی github=false)
  const LinkRef.gh(this.repo, this.tag, this.file)
      : github = true,
        url = '';
  const LinkRef.direct(this.url)
      : github = false,
        repo = '',
        tag = '',
        file = '';
}

LinkRef? parseUpdateLink(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  final short = RegExp(r'^([A-Za-z0-9-]{1,39})/([A-Za-z0-9_.-]{1,100})$').firstMatch(s);
  if (short != null) return LinkRef.gh('${short[1]}/${short[2]}', '', '');
  if (!RegExp(r'^[a-z][a-z0-9+.-]*://', caseSensitive: false).hasMatch(s)) s = 'https://$s';
  final u = Uri.tryParse(s);
  if (u == null || u.host.isEmpty || (u.scheme != 'https' && u.scheme != 'http')) return null;
  final seg = [for (final e in u.pathSegments) if (e.isNotEmpty) e];
  final host = u.host.toLowerCase();
  String dec(String x) {
    try {
      return Uri.decodeComponent(x);
    } catch (_) {
      return x;
    }
  }

  if (host == 'github.com' || host == 'www.github.com') {
    if (seg.length < 2) return null;
    final repo = '${seg[0]}/${seg[1].replaceAll(RegExp(r'\.git$'), '')}';
    if (seg.length >= 5 && seg[2] == 'releases' && seg[3] == 'download') {
      return LinkRef.gh(repo, dec(seg[4]), seg.length > 5 ? dec(seg.sublist(5).join('/')) : '');
    }
    if (seg.length >= 5 && seg[2] == 'releases' && seg[3] == 'tag') return LinkRef.gh(repo, dec(seg.sublist(4).join('/')), '');
    return LinkRef.gh(repo, '', '');
  }
  if (host == 'api.github.com') {
    if (seg.length >= 3 && seg[0] == 'repos') {
      final repo = '${seg[1]}/${seg[2]}';
      if (seg.length >= 6 && seg[3] == 'releases' && seg[4] == 'tags') return LinkRef.gh(repo, dec(seg[5]), '');
      return LinkRef.gh(repo, '', '');
    }
    return null;
  }
  return LinkRef.direct(s);
}

/// نام فایل از انتهای یک لینک مستقیم
String fileNameOfUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return url;
  final seg = [for (final e in u.pathSegments) if (e.isNotEmpty) e];
  if (seg.isEmpty) return u.host;
  try {
    return Uri.decodeComponent(seg.last);
  } catch (_) {
    return seg.last;
  }
}

/// نسخه‌ی x.y.z از تگ یا نام فایل؛ خالی اگر پیدا نشد
String guessVersion(String s) {
  final m = RegExp(r'\d+(?:\.\d+)+').firstMatch(s);
  return m == null ? '' : m.group(0)!;
}

String fmtSize(int b) {
  if (b <= 0) return '';
  if (b >= 1073741824) return '${(b / 1073741824).toStringAsFixed(2)} GB';
  if (b >= 1048576) return '${(b / 1048576).toStringAsFixed(1)} MB';
  return '${(b / 1024).toStringAsFixed(0)} KB';
}

// ---------------------------------------------------------------------------
// مانیفست آپدیت: داخل کلید همگام‌سازی update_manifest ذخیره می‌شود و اپ کاربر بی‌صدا می‌خواندش
// ---------------------------------------------------------------------------
class UpAsset {
  final UpPlat plat;
  final String arch;
  final bool installer;
  final String name;
  final String url;
  final int size;
  const UpAsset(this.plat, this.arch, this.installer, this.name, this.url, this.size);

  int get bits => upBitsOf(arch);

  Map<String, dynamic> toJson() => {'p': plat.name, 'a': arch, 'b': bits, 'n': name, 'u': url, 's': size, 'i': installer ? 1 : 0};

  factory UpAsset.fromJson(Map<dynamic, dynamic> m) => UpAsset(
        upPlatFromKey('${m['p'] ?? ''}'),
        '${m['a'] ?? 'unknown'}',
        m['i'] == 1,
        '${m['n'] ?? ''}',
        '${m['u'] ?? ''}',
        (m['s'] as num?)?.toInt() ?? 0,
      );
}

class UpManifest {
  final String version;
  final String notes;
  final String at;
  final List<UpAsset> assets;
  const UpManifest(this.version, this.notes, this.at, this.assets);

  String encode() => jsonEncode({
        'v': 1,
        'version': version,
        'tag': 'v$version',
        'notes': notes.length > 1500 ? notes.substring(0, 1500) : notes,
        'at': at,
        'assets': [for (final a in assets) a.toJson()],
      });

  static UpManifest? decode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return null;
      final list = <UpAsset>[
        for (final e in (j['assets'] as List? ?? const []))
          if (e is Map) UpAsset.fromJson(e),
      ];
      return UpManifest('${j['version'] ?? ''}', '${j['notes'] ?? ''}', '${j['at'] ?? ''}', list);
    } catch (_) {
      return null;
    }
  }
}
