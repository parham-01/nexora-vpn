import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'api.dart';
import 'store.dart';
import 'updater.dart';

/// همگام‌سازی خودکار و بی‌صدای تنظیمات از اپ ادمین.
///
/// ادمین مقدارها را داخل Supabase می‌گذارد (کلیدهای sync.*)؛ این کلاس آن‌ها را هر ۱۵ ثانیه
/// (و هنگام شروع/برگشت به برنامه) می‌خواند، روی دستگاه کش می‌کند و اعمال می‌کند.
/// هیچ پیام، پرسش یا رابط کاربری نشان داده نمی‌شود. اتصال فعلی هم قطع نمی‌شود؛
/// مقدار جدید از اتصال بعدی استفاده می‌شود.
///
/// نوع کلیدها:
///  • مقدارهای راه‌دور (resolvers، update_repo، ...):
///    با RemoteSettings.str(کلید, پیش‌فرض) خوانده می‌شوند و مقدار ادمین بر مقدار داخل بیلد اولویت دارد.
///  • پیش‌فرض تنظیمات (pref.<کلید>): هر بار ادمین مقدار را عوض کند یک‌بار روی تنظیمات دستگاه نوشته می‌شود؛
///    بعد از آن کاربر می‌تواند خودش عوضش کند تا دفعه‌ی بعد که ادمین مقدار را تغییر دهد.
class RemoteSettings {
  static Map<String, String> _v = {};
  static Timer? _timer;
  static bool _busy = false;
  static bool _inited = false;

  /// با هر تغییر واقعی مقدارها یک واحد زیاد می‌شود (برای کسانی که بخواهند بشنوند)
  static final ValueNotifier<int> rev = ValueNotifier(0);

  /// تنظیمات کاربر که ادمین اجازه‌ی تعیین پیش‌فرضشان را دارد (b = بولین، s = متن)
  static const Map<String, String> _prefKinds = {
    'personal_tunnel': 'b',
    'stealth_fragment': 'b',
    'auto_timezone_sync': 'b',
  };

  /// کش دیسک را می‌خواند (بعد از Store.init صدا زده شود)
  static void init() {
    if (_inited) return;
    _inited = true;
    try {
      final raw = Store.getStr('rs_cache');
      if (raw.isNotEmpty) {
        final m = jsonDecode(raw);
        if (m is Map) _v = {for (final e in m.entries) '${e.key}': '${e.value}'};
      }
    } catch (_) {}
  }

  /// مقدار راه‌دور؛ اگر ادمین چیزی نگذاشته باشد [def]
  static String str(String key, [String def = '']) {
    final v = (_v[key] ?? '').trim();
    return v.isEmpty ? def : v;
  }

  static bool? boolOf(String key) {
    final v = (_v[key] ?? '').trim().toLowerCase();
    if (v == 'true' || v == '1' || v == 'on') return true;
    if (v == 'false' || v == '0' || v == 'off') return false;
    return null;
  }

  /// شروع بررسی دوره‌ای (یک‌بار)
  static void start() {
    init();
    _timer ??= Timer.periodic(const Duration(seconds: 15), (_) => refresh());
    unawaited(refresh());
  }

  static String _sig(Map<String, String> m) {
    final k = m.keys.toList()..sort();
    return k.map((e) => '$e=${m[e]}').join('\u0001');
  }

  static Future<void> refresh() async {
    if (_busy) return;
    _busy = true;
    try {
      final got = await Api.publicSettings();
      if (got == null) return; // اینترنت/SQL نیست؛ مقدارهای کش‌شده می‌مانند
      final changed = _sig(got) != _sig(_v);
      final newUpdate = got['update_manifest'] != _v['update_manifest'];
      _v = got;
      if (changed) {
        await Store.setQuiet('rs_cache', jsonEncode(got));
        rev.value++;
      }
      if (newUpdate) unawaited(Updater.checkQuiet());
      await _apply(got); // هر بار (ارزان است) تا اگر نوشتن قبلی ناقص ماند کامل شود
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  static Future<void> _apply(Map<String, String> m) async {
    // 1) پیش‌فرض تنظیمات کاربر
    for (final e in _prefKinds.entries) {
      final k = e.key;
      final remote = (m['pref.$k'] ?? '').trim();
      final applied = Store.getStr('rs_applied.$k');
      if (remote == applied) continue; // همان مقداری که قبلاً اعمال شده
      if (remote.isEmpty) {
        // ادمین مقدار را برداشت: تنظیم کاربر دست‌نخورده می‌ماند
        await Store.removeQuiet('rs_applied.$k');
        continue;
      }
      if (e.value == 'b') {
        final b = remote == 'true' ? true : (remote == 'false' ? false : null);
        if (b == null) continue;
        await Store.setBool(k, b);
      } else {
        await Store.setStr(k, remote);
      }
      await Store.setQuiet('rs_applied.$k', remote);
    }

  }
}
