import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'personal_tunnel.dart';
import 'store.dart';

/// مرکز خطاها:
///  • هر خطا با قالب بخش‌بندی‌شده و خوانا (خلاصه / دستگاه / شبکه / جزئیات / رویدادهای اخیر) به پنل ادمین می‌رود؛
///  • کاربر فقط یک پیام کوتاه در بالای صفحه می‌بیند (در همه‌ی بخش‌ها)؛
///  • خطاهای کنترل‌نشده‌ی برنامه هم خودکار ثبت می‌شوند.
class ErrorCenter {
  // ---------- رویدادهای اخیر (برای زمینه‌ی هر گزارش) ----------
  static final List<String> _crumbs = <String>[];

  static void crumb(String s) {
    final d = DateTime.now();
    String z(int n) => n.toString().padLeft(2, '0');
    final t = s.length > 140 ? s.substring(0, 140) : s;
    _crumbs.add('${z(d.hour)}:${z(d.minute)}:${z(d.second)}  $t');
    if (_crumbs.length > 12) _crumbs.removeAt(0);
  }

  // ---------- پیام کوتاه برای کاربر ----------
  static String _engineName(String engine) {
    final e = engine.toLowerCase();
    if (e.contains('sing')) return 'sing-box';
    return '';
  }

  /// پیام یک‌خطی و ساده؛ جزئیات فقط در پنل ادمین می‌رود.
  static String brief(String code, {String engine = ''}) {
    final en = _engineName(engine);
    final tag = en.isEmpty ? '' : ' ($en)';
    switch (code) {
      case 'busy':
        return 'در حال اتصال...';
      case 'cancelled':
        return 'اتصال لغو شد';
      case 'permission':
        return 'متصل نشد • دسترسی VPN داده نشد';
      case 'no_config':
      case 'no_valid_ping':
      case 'server_dns':
        return 'متصل نشد • سرور در دسترس نیست$tag';
      case 'no_internet':
      case 'no_data':
      case 'tunnel_no_internet':
      case 'chain_failed':
        return 'متصل نشد • اینترنت از تونل عبور نکرد$tag';
      case 'timeout':
      case 'core_timeout':
        return 'متصل نشد • سرور جواب نداد$tag';
      case 'core_failed':
      case 'bad_link':
        return 'متصل نشد • کانفیگ مشکل دارد$tag';
      case 'core_missing':
      case 'no_core':
      case 'core_exec':
        return 'متصل نشد • هسته روی این دستگاه اجرا نشد$tag';
      case 'core_disabled':
        return 'متصل نشد • این هسته غیرفعال است';
      case 'awg_unsupported':
        return 'متصل نشد • این پروتکل روی این دستگاه پشتیبانی نمی‌شود';
      default:
        return 'متصل نشد • دوباره تلاش کن$tag';
    }
  }

  // ---------- قالب گزارش ادمین ----------
  static String _osv() {
    final v = Platform.operatingSystemVersion.replaceAll('\n', ' ');
    return v.length > 70 ? v.substring(0, 70) : v;
  }

  /// قالب یکسان برای همه‌ی گزارش‌ها: بخش‌ها با «━ عنوان» شروع می‌شوند (پنل ادمین همین را به بخش تبدیل می‌کند).
  static String compose({required String area, required String code, String reason = '', String detail = '', String engine = ''}) {
    final b = StringBuffer();
    b.writeln('━ خلاصه');
    b.writeln('نتیجه: ${reason.trim().isEmpty ? brief(code) : reason.trim()}');
    b.writeln('کد: $code');
    b.writeln('محل: $area');
    b.writeln('━ دستگاه و برنامه');
    b.writeln('پلتفرم: ${Platform.operatingSystem} ${_osv()}');
    b.writeln('نسخه‌ی برنامه: $kAppVersion');
    b.writeln('زمان دستگاه: ${DateTime.now().toIso8601String().replaceFirst('T', ' ').split('.').first}');
    b.writeln('━ شبکه و تنظیمات');
    final eng = Store.getStr('engine');
    b.writeln('هسته‌ی انتخابی: ${eng.isEmpty ? 'auto' : eng}');
    if (engine.isNotEmpty) b.writeln('موتور/مسیر اتصال: $engine');
    b.writeln('تونل شخصی: ${Store.personalTunnel ? 'روشن' : 'خاموش'}');
    final pr = PersonalTunnel.report.value;
    if (pr != null) b.writeln('آی‌پی: ${pr.text}');
    if (detail.trim().isNotEmpty) {
      b.writeln('━ جزئیات');
      b.writeln(detail.trim());
    }
    if (_crumbs.isNotEmpty && code != 'ok') {
      b.writeln('━ آخرین رویدادهای برنامه');
      b.writeln(_crumbs.join('\n'));
    }
    return b.toString().trimRight();
  }

  // ---------- ثبت در پنل ادمین (با حذف تکراری و سقف تعداد) ----------
  static final Map<String, int> _seen = <String, int>{};
  static int _sent = 0;

  static Future<void> log(String area, String code, {String reason = '', String detail = '', String config = '', String engine = '', String core = '', int ms = 0}) async {
    final sig = '$area|$code|${detail.length > 120 ? detail.substring(0, 120) : detail}';
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = _seen[sig];
    if (last != null && now - last < 300000) return; // همان خطا تا ۵ دقیقه دوباره ارسال نمی‌شود
    if (_sent >= 40) return; // سقف هر بار اجرای برنامه
    _seen[sig] = now;
    _sent++;
    await Api.logError(area, code, detail: detail, config: config, reason: reason, engine: engine, core: core, ms: ms);
  }

  /// یک خطا: پیام کوتاه برای کاربر (بالای صفحه) + گزارش کامل برای ادمین.
  static void fail(String area, String code, {required String msg, String reason = '', String detail = '', bool show = true}) {
    crumb('$area: $msg');
    if (show) banner(msg);
    unawaited(log(area, code, reason: reason.isEmpty ? msg : reason, detail: detail));
  }

  // ---------- نوار پیام بالای صفحه (در همه‌ی بخش‌ها) ----------
  static final ValueNotifier<({String msg, bool error})?> current = ValueNotifier(null);
  static Timer? _t;

  static void banner(String msg, {bool error = true, int seconds = 6}) {
    if (msg.trim().isEmpty) return;
    current.value = (msg: msg, error: error);
    _t?.cancel();
    _t = Timer(Duration(seconds: seconds), () => current.value = null);
  }

  static void dismiss() {
    _t?.cancel();
    current.value = null;
  }

  // ---------- خطاهای کنترل‌نشده‌ی برنامه ----------
  static DateTime _lastAppBanner = DateTime.fromMillisecondsSinceEpoch(0);

  static void _app(String where, Object e, StackTrace? st) {
    final msg = '$e';
    if (msg.contains('overflowed by') || msg.contains('A RenderFlex')) return; // خطای ظاهری، نه عملکردی
    final first = msg.split('\n').first;
    final stack = (st ?? StackTrace.empty).toString().split('\n').where((l) => l.trim().isNotEmpty).take(14).join('\n');
    crumb('خطای برنامه: ${first.length > 100 ? first.substring(0, 100) : first}');
    unawaited(log('خطای برنامه / $where', 'app_error', reason: first.length > 200 ? first.substring(0, 200) : first, detail: 'استثنا: $msg\n\nStack:\n$stack'));
    if (DateTime.now().difference(_lastAppBanner).inSeconds > 120) {
      _lastAppBanner = DateTime.now();
      banner('مشکلی پیش آمد؛ گزارش برای پشتیبانی ارسال شد', error: false);
    }
  }

  static void install() {
    final prev = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails d) {
      prev?.call(d);
      _app('رابط کاربری', d.exception, d.stack);
    };
    PlatformDispatcher.instance.onError = (Object e, StackTrace st) {
      _app('پس‌زمینه', e, st);
      return true;
    };
  }
}

/// نوار پیام کوتاه بالای همه‌ی صفحه‌ها (زیر نوار وضعیت)؛ با لمس بسته می‌شود.
class ErrorBannerHost extends StatelessWidget {
  final Widget child;
  const ErrorBannerHost({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Stack(children: [
      Positioned.fill(child: child),
      Positioned(
        top: top + 8,
        left: 12,
        right: 12,
        child: ValueListenableBuilder<({String msg, bool error})?>(
          valueListenable: ErrorCenter.current,
          builder: (context, m, _) {
            if (m == null) return const SizedBox.shrink();
            final col = m.error ? const Color(0xFFD64545) : const Color(0xFF3D7BFF);
            return Material(
              type: MaterialType.transparency,
              child: GestureDetector(
                onTap: ErrorCenter.dismiss,
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    decoration: BoxDecoration(
                      color: col.withOpacity(0.96),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 14, offset: Offset(0, 4))],
                    ),
                    child: Row(children: [
                      Icon(m.error ? Icons.error_outline_rounded : Icons.info_outline_rounded, color: Colors.white, size: 21),
                      const SizedBox(width: 10),
                      Expanded(child: Text(m.msg, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700, height: 1.4))),
                      const SizedBox(width: 6),
                      const Icon(Icons.close_rounded, color: Colors.white70, size: 18),
                    ]),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}
