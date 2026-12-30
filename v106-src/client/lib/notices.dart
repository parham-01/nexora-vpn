import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'sim_env.dart';
import 'store.dart';
import 'updater.dart';

/// ارقام فارسی برای نمایش
String faDigits(Object v) {
  const en = '0123456789';
  const fa = '۰۱۲۳۴۵۶۷۸۹';
  final s = '$v';
  final b = StringBuffer();
  for (final ch in s.split('')) {
    final i = en.indexOf(ch);
    b.write(i < 0 ? ch : fa[i]);
  }
  return b.toString();
}

/// اندازه‌ی خوانا: «۱۲٫۴ مگابایت» / «۸۰۰ کیلوبایت»
String humanSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes >= 1048576) return '${faDigits((bytes / 1048576).toStringAsFixed(1))} مگابایت';
  return '${faDigits((bytes / 1024).round())} کیلوبایت';
}

/// یک اعلان که ادمین برای کاربران گذاشته (جدول messages)
class Notice {
  Notice({
    required this.id,
    required this.at,
    required this.title,
    required this.body,
    required this.kind,
    required this.pinned,
    required this.popup,
    required this.imageUrl,
    required this.fileUrl,
    required this.fileName,
    required this.fileSize,
    required this.buttonLabel,
    required this.buttonUrl,
    required this.platform,
    required this.version,
  });

  final int id;
  final DateTime? at;
  final String title, body, kind, imageUrl, fileUrl, fileName, buttonLabel, buttonUrl, platform, version;
  final int fileSize;
  final bool pinned, popup;

  static String _s(Object? v) => v == null ? '' : '$v'.trim();

  factory Notice.fromMap(Map<String, dynamic> m) => Notice(
        id: (m['id'] as num?)?.toInt() ?? 0,
        at: DateTime.tryParse(_s(m['created_at']))?.toLocal(),
        title: _s(m['title']),
        body: _s(m['body']),
        kind: _s(m['kind']).isEmpty ? 'info' : _s(m['kind']),
        pinned: m['pinned'] == true,
        popup: m['popup'] == true,
        imageUrl: _s(m['image_url']),
        fileUrl: _s(m['file_url']),
        fileName: _s(m['file_name']),
        fileSize: (m['file_size'] as num?)?.toInt() ?? 0,
        buttonLabel: _s(m['button_label']),
        buttonUrl: _s(m['button_url']),
        platform: _s(m['platform']).isEmpty ? 'all' : _s(m['platform']).toLowerCase(),
        version: _s(m['version']),
      );

  bool get hasImage => imageUrl.startsWith('https://');
  bool get hasFile => fileUrl.startsWith('https://');
  bool get hasButton => buttonUrl.startsWith('https://') || buttonUrl.startsWith('http://') || buttonUrl.startsWith('tg://');

  /// آیا این اعلان برای سیستم‌عامل همین دستگاه است؟
  bool get forThisDevice {
    final here = SimEnv.isAndroid ? 'android' : (SimEnv.isWindows ? 'windows' : (SimEnv.isMac ? 'macos' : (SimEnv.isLinux ? 'linux' : '')));
    if (platform == 'all' || platform.isEmpty) return true;
    if (platform == 'desktop') return here == 'windows' || here == 'macos' || here == 'linux';
    return platform.split(',').map((e) => e.trim()).contains(here);
  }
}

/// دریافت دوره‌ای اعلان‌ها، کش روی دستگاه و وضعیت «خوانده شده»
class Notices {
  static List<Notice> items = [];
  static final ValueNotifier<int> rev = ValueNotifier(0);
  static final Set<int> _read = {};
  static final Set<int> _popupDone = {};
  static final Map<String, Uint8List> _img = {};
  static Timer? _timer;
  static bool _busy = false, _inited = false;

  /// زنگ بالای صفحه به هر دو تغییر (اعلان جدید / آپدیت جدید) گوش می‌دهد
  static Listenable get listenable => Listenable.merge([rev, Updater.available]);

  static int get unread => items.where((e) => !_read.contains(e.id)).length;

  /// عدد روی زنگ: اعلان‌های نخوانده + (۱ اگر آپدیت جدید هست)
  static int get badge => unread + (Updater.available.value != null ? 1 : 0);

  static bool isRead(int id) => _read.contains(id);

  static void init() {
    if (_inited) return;
    _inited = true;
    try {
      final r = Store.getStr('notice_read');
      for (final p in r.split(',')) {
        final n = int.tryParse(p.trim());
        if (n != null) _read.add(n);
      }
      final raw = Store.getStr('notice_cache');
      if (raw.isNotEmpty) {
        final l = jsonDecode(raw);
        if (l is List) items = _parse(l);
      }
    } catch (_) {}
  }

  static List<Notice> _parse(List l) {
    final out = <Notice>[];
    for (final e in l) {
      if (e is Map) {
        final n = Notice.fromMap(Map<String, dynamic>.from(e));
        if (n.id != 0 && n.forThisDevice && (n.title.isNotEmpty || n.body.isNotEmpty || n.hasImage || n.hasFile)) out.add(n);
      }
    }
    return out;
  }

  /// شروع دریافت دوره‌ای (یک‌بار): هر ۶۰ ثانیه اعلان‌ها، و هر ~۱۰ دقیقه بررسی آپدیت
  static void start() {
    init();
    _timer ??= Timer.periodic(const Duration(seconds: 60), (_) => refresh());
    unawaited(refresh());
  }

  static Future<void> refresh({bool checkUpdate = false}) async {
    if (_busy) return;
    _busy = true;
    try {
      final got = await Api.notices();
      if (got != null) {
        final next = _parse(got);
        final changed = jsonEncode(got) != Store.getStr('notice_cache');
        items = next;
        if (changed) {
          await Store.setQuiet('notice_cache', jsonEncode(got));
          // اعلان‌های حذف‌شده از لیست «خوانده‌شده‌ها» هم پاک شوند تا فایل بزرگ نشود
          final ids = items.map((e) => e.id).toSet();
          _read.removeWhere((e) => !ids.contains(e));
          await _saveRead();
          rev.value++;
        }
      }
      final stale = DateTime.now().difference(Updater.checkedAt) > const Duration(minutes: 10);
      if ((checkUpdate || stale) && Updater.supported && !SimEnv.active) unawaited(Updater.checkQuiet());
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  static Future<void> _saveRead() => Store.setQuiet('notice_read', _read.join(','));

  static Future<void> markRead(int id) async {
    if (_read.add(id)) {
      await _saveRead();
      rev.value++;
    }
  }

  static Future<void> markAllRead() async {
    final before = _read.length;
    for (final e in items) {
      _read.add(e.id);
    }
    if (_read.length != before) {
      await _saveRead();
      rev.value++;
    }
  }

  /// اعلانی که «پاپ‌آپ» است، هنوز خوانده نشده و در این اجرا نشان داده نشده
  static Notice? nextPopup() {
    for (final e in items) {
      if (e.popup && !_read.contains(e.id) && !_popupDone.contains(e.id)) return e;
    }
    return null;
  }

  static void popupShown(Notice n) => _popupDone.add(n.id);

  /// عکس اعلان (با کش حافظه)
  static Future<Uint8List?> image(String url) async {
    final c = _img[url];
    if (c != null) return c;
    final b = await Api.fetchBytes(url);
    if (b != null && b.isNotEmpty) {
      if (_img.length > 24) _img.remove(_img.keys.first);
      _img[url] = b;
    }
    return b;
  }
}
