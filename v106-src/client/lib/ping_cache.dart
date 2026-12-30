import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'sim_env.dart';

/// کش نتایج تست پینگ: هر نتیجه ۴ ساعت نگه داشته می‌شود (حتی بعد از بستن برنامه)
/// و بعد از ۴ ساعت خودکار پاک می‌شود. رابط آن مثل Map<String, int> است.
class PingCache extends MapBase<String, int> {
  static const Duration ttl = Duration(hours: 4);
  static const String _key = 'ping_cache_v1';

  final Map<String, int> _v = {};
  final Map<String, int> _t = {};
  Timer? _saveTimer;
  Timer? _purgeTimer;
  bool _loaded = false;

  /// وقتی نتیجه‌ای منقضی و پاک شد صدا زده می‌شود (برای به‌روزرسانی UI)
  void Function()? onExpire;

  bool _expired(int t, int now) {
    final age = now - t;
    return age < 0 || age >= ttl.inMilliseconds;
  }

  /// آخرین زمانی که یک نتیجه‌ی معتبر ثبت شده
  DateTime? get newestAt {
    _purge(notify: false);
    if (_t.isEmpty) return null;
    var m = 0;
    for (final t in _t.values) {
      if (t > m) m = t;
    }
    return DateTime.fromMillisecondsSinceEpoch(m);
  }

  /// بارگذاری از حافظه‌ی دائمی (یک‌بار) و شروع پاک‌سازی خودکار
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final m = jsonDecode(raw);
        if (m is Map) {
          final now = DateTime.now().millisecondsSinceEpoch;
          m.forEach((k, e) {
            if (e is List && e.length == 2 && e[0] is num && e[1] is num) {
              final t = (e[1] as num).toInt();
              // نتیجه‌ی تازه‌تر همین اجرا را بازنویسی نکن
              if (!_expired(t, now) && !_t.containsKey('$k')) {
                _v['$k'] = (e[0] as num).toInt();
                _t['$k'] = t;
              }
            }
          });
        }
      }
    } catch (_) {}
    _purge(notify: false);
    _scheduleSave();
    _purgeTimer ??= Timer.periodic(const Duration(minutes: 1), (_) => _purge());
  }

  void _purge({bool notify = true}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final dead = [for (final e in _t.entries) if (_expired(e.value, now)) e.key];
    if (dead.isEmpty) return;
    for (final k in dead) {
      _v.remove(k);
      _t.remove(k);
    }
    _scheduleSave();
    if (notify) onExpire?.call();
  }

  void _scheduleSave() {
    if (!_loaded) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _save);
  }

  Future<void> _save() async {
    if (SimEnv.active) return;
    try {
      final p = await SharedPreferences.getInstance();
      if (_v.isEmpty) {
        await p.remove(_key);
        return;
      }
      await p.setString(_key, jsonEncode({for (final k in _v.keys) k: [_v[k], _t[k]]}));
    } catch (_) {}
  }

  @override
  int? operator [](Object? key) {
    final t = _t[key];
    if (t == null) return null;
    if (_expired(t, DateTime.now().millisecondsSinceEpoch)) {
      _v.remove(key);
      _t.remove(key);
      _scheduleSave();
      return null;
    }
    return _v[key];
  }

  @override
  void operator []=(String key, int value) {
    _v[key] = value;
    _t[key] = DateTime.now().millisecondsSinceEpoch;
    _scheduleSave();
  }

  @override
  bool containsKey(Object? key) => this[key] != null;

  @override
  Iterable<String> get keys {
    _purge(notify: false);
    return _v.keys;
  }

  @override
  int? remove(Object? key) {
    final r = this[key];
    _v.remove(key);
    _t.remove(key);
    _scheduleSave();
    return r;
  }

  @override
  void clear() {
    _v.clear();
    _t.clear();
    _scheduleSave();
  }
}
