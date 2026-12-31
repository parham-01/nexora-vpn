// تست پینگ واقعی کانفیگ‌های استخر GitHub روی اینترنت خودِ کاربر.
// فقط وقتی VPN خاموش و اپ باز است؛ هر بار حداکثر ۳ کانفیگ، هر ~۲۵ دقیقه. نتیجه فقط «پینگ» است (ms)، چیز دیگری فرستاده نمی‌شود.
import 'dart:async';

import 'api.dart';
import 'public_configs.dart';
import 'sim_env.dart';
import 'store.dart';
import 'vpn_service.dart';

class PoolTester {
  static Timer? _t;
  static Timer? _t2;
  static bool _busy = false;
  static bool _busy2 = false;

  static void start() {
    if (_t != null) return;
    _t = Timer.periodic(const Duration(minutes: 25), (_) => _run());
    Timer(const Duration(minutes: 3), _run);
    // بررسی ساعتی کانفیگ‌های موجود: هر چند دقیقه یک‌بار می‌پرسد کدام کانفیگ نوبتش رسیده (سرور هر کانفیگ را فقط ساعتی می‌دهد)
    _t2 = Timer.periodic(const Duration(minutes: 12), (_) => _recheck());
    Timer(const Duration(minutes: 5), _recheck);
  }

  static Future<void> _recheck() async {
    if (_busy2 || SimEnv.active) return;
    if (!Store.getBool('poolTest', true)) return;
    final v = VpnService.I;
    bool idle() => v.status.value.phase == Phase.off && !v.isConnecting;
    if (!idle()) return;
    _busy2 = true;
    try {
      final rows = await Api.poolRecheckNext(5);
      for (final r in rows) {
        if (!idle()) break;
        final id = '${r['id']}';
        final link = '${r['link']}';
        if (id.isEmpty || link.isEmpty) continue;
        final ms = await v.relayPing(link).timeout(const Duration(seconds: 20), onTimeout: () => -1);
        if (!idle()) break;
        await Api.poolRecheckReport(id, ms);
      }
    } catch (_) {
    } finally {
      _busy2 = false;
    }
  }

  static Future<void> _run() async {
    // مسیر اصلی حالا کانفیگ عمومی مستقیم روی دستگاه است؛ تست کاندیدهای استخر
    // فقط وقتی آن بخش از پنل ادمین خاموش شده باشد انجام می‌شود.
    if (PublicConfigs.enabled) return;
    if (_busy || SimEnv.active) return;
    if (!Store.getBool('poolTest', true)) return;
    final v = VpnService.I;
    bool idle() => v.status.value.phase == Phase.off && !v.isConnecting;
    if (!idle()) return;
    _busy = true;
    try {
      final rows = await Api.poolNext(3);
      for (final r in rows) {
        if (!idle()) break;
        final id = '${r['id']}';
        final link = '${r['link']}';
        if (id.isEmpty || link.isEmpty) continue;
        final ms = await v.relayPing(link).timeout(const Duration(seconds: 20), onTimeout: () => -1);
        if (!idle()) break; // اگر وسط تست کاربر وصل شد، نتیجه‌ی مخدوش نفرست
        await Api.poolReport(id, ms);
      }
    } catch (_) {
    } finally {
      _busy = false;
    }
  }
}
