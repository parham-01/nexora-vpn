import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show HapticFeedback, MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener, AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'api.dart';
import 'cores.dart';
import 'remote_settings.dart';
import 'direct_engine.dart';
import 'singbox_config.dart';
import 'dns_tunnel.dart';
import 'error_center.dart';
import 'personal_tunnel.dart';
import 'ping_cache.dart';
import 'store.dart';
import 'sim_env.dart';
import 'app_tunnel.dart';
import 'vpn_android.dart';
import 'xray_config.dart';

enum Phase { off, connecting, on }

enum StepPhase { wait, run, done, fail }

class StepView {
  final String title;
  final String detail;
  final StepPhase state;
  const StepView(this.title, this.state, [this.detail = '']);
}

class PingRes {
  final String name;
  final int ms;
  const PingRes(this.name, this.ms);
}

class _Sem {
  _Sem(this.n);
  int n;
  final List<Completer<void>> _q = [];

  Future<void> acquire() async {
    if (n > 0) {
      n--;
      return;
    }
    final c = Completer<void>();
    _q.add(c);
    await c.future;
  }

  void release() {
    if (_q.isNotEmpty) {
      _q.removeAt(0).complete();
    } else {
      n++;
    }
  }
}

class VpnStatus {
  final Phase phase;
  final int up, down, upSpeed, downSpeed, seconds;
  const VpnStatus(this.phase, {this.up = 0, this.down = 0, this.upSpeed = 0, this.downSpeed = 0, this.seconds = 0});
  static const idle = VpnStatus(Phase.off);
}

class VpnService with WidgetsBindingObserver {
  static final VpnService I = VpnService._();
  VpnService._();

  final ValueNotifier<VpnStatus> status = ValueNotifier(VpnStatus.idle);
  final ValueNotifier<Geo?> geo = ValueNotifier(null);
  final ValueNotifier<String> note = ValueNotifier('');

  final ValueNotifier<List<StepView>> steps = ValueNotifier(const []);
  final ValueNotifier<List<DnsResult>> dnsResults = ValueNotifier(const []);
  final ValueNotifier<List<PingRes>> pingResults = ValueNotifier(const []);
  final _Sem _winSem = _Sem(Platform.isAndroid ? 3 : 8);
  final _Sem _pingSem = _Sem(16);

  final _Sem _v2Gate = _Sem(1);
  int _pingEpoch = 0;
  final Set<Process> _pingProcs = {};

  final PingCache pingCache = PingCache();
  DateTime? pingCacheAt;
  final ValueNotifier<int> pingCacheRev = ValueNotifier(0);
  bool _cacheUsed = false;
  bool _bgPinging = false;
  List<DnsResult> _dns = const [];
  bool _askingPermission = false;
  bool _leftApp = false;
  Timer? _clearSteps;
  final AndroidVpn _android = AndroidVpn();
  bool _ready = false;
  Process? _proc;
  Process? _sbProc;
  File? _sbCfg;
  bool _sbDead = false;
  final Map<String, String> _ipCache = {};
  Timer? _tick;
  Timer? _ping;
  int _lastUp = 0;
  int _lastDown = 0;
  String _protocol = '';
  String _transport = '';
  String _session = '';
  final ValueNotifier<int> health = ValueNotifier(0);

  /// زمان پاسخ واقعیِ همین لوکیشنِ متصل‌شده (میلی‌ثانیه): ۰ = در حال سنجش، ۱- = سنجش ناموفق، مثبت = پینگ واقعی.
  /// بعد از هر اتصال، چند درخواست HTTP کامل (generate_204) از داخل خود تونل زده می‌شود؛ هیچ عددی از کش یا ساختگی نیست.
  final ValueNotifier<int> connectedMs = ValueNotifier(0);
  int _msEpoch = 0;

  /// حداقل زمان مرحله‌ی اتصال: فرایند اتصال حدود ۱۰ ثانیه طول می‌کشد و در همین مدت پایداری تونل با پینگ‌های واقعی سنجیده می‌شود.
  static const int kConnectMinMs = 10000;
  bool _settling = false;
  bool _recovering = false;
  bool _cfgGone = false;
  final List<DateTime> _recoverAt = [];

  /// اتصال مجدد خودکار وقتی اتصال بدون درخواست کاربر پرید (قابل خاموش‌شدن از تنظیمات)
  bool get _keepAlive => Store.getBool('keep_alive', true);
  bool get _emergency => Store.getBool('emergency_mode', true);
  bool get _lowBattery => Store.getBool('low_battery', false);
  bool _stopRequested = false;

  bool _canRecover() {
    final now = DateTime.now();
    _recoverAt.removeWhere((t) => now.difference(t).inMinutes >= 10);
    return _emergency || _recoverAt.length < 3;
  }
  final ValueNotifier<int> homeRev = ValueNotifier(0);

  Future<void> _captureHome() async {
    try {
      final g = await Api.geo(attempts: 1);
      if (g == null || g.code.length != 2) return;
      if (status.value.phase != Phase.connecting || _reported) return;
      await Store.setStr('homeGeoCode', g.code.toUpperCase());
      await Store.setStr('homeGeoIp', g.ip);
      await Store.setStr('homeGeoName', g.country);
      await Store.setStr('homeGeoCity', g.city);
      homeRev.value++;
    } catch (_) {}
  }

  Timer? _healthT;
  int _healthFails = 0;
  Timer? _speedT;
  int _baseMs = 0;
  int _slowChecks = 0;
  int _peakDown = 0;
  DateTime? _lastSwitchAt;
  DateTime? _lastWarnAt;
  bool _switching = false;

  /// هشدار قطع اتصال ناگهانی (نه قطع دستی): بنر بالای صفحه + یادداشت خانه + ویبره، حداکثر هر ۳۰ ثانیه.
  void _warnDisconnect(String why) {
    if (!Store.getBool('disconnect_warn', true)) return;
    final now = DateTime.now();
    if (_lastWarnAt != null && now.difference(_lastWarnAt!).inSeconds < 30) return;
    _lastWarnAt = now;
    note.value = '⚠️ اتصال قطع شد؛ $why';
    ErrorCenter.banner('⚠️ هشدار: اتصال VPN قطع شد', seconds: 8);
    if (Store.getBool('haptic', true)) HapticFeedback.heavyImpact();
    _alog('هشدار قطع اتصال: $why');
  }

  /// تغییر خودکار سرور هنگام افت سرعت: هر ۱۵ ثانیه پینگ واقعی تونل سنجیده می‌شود؛
  /// اگر دو بار پشت‌سرهم خیلی بدتر از خط مبنای همین اتصال شد (و سرعت دانلود هم نسبت به اوج افت کرده بود
  /// یا پینگ خیلی بالا بود)، به بهترین سرور بعدی وصل می‌شود. کول‌داون ۵ دقیقه‌ای جلوی جابه‌جایی پی‌درپی را می‌گیرد.
  Future<void> _speedCheck() async {
    if (_switching || _recovering || _connecting || !_reported || status.value.phase != Phase.on) return;
    if (!Store.getBool('auto_switch_speed', true)) return;
    if (status.value.seconds < 45) return;
    final d = await _oneTunnelDelay();
    if (!_reported || status.value.phase != Phase.on) return;
    if (d <= 0) return; // قطعی کامل را مسیر سلامت/اتصال مجدد مدیریت می‌کند
    if (_baseMs == 0 || d < _baseMs) _baseMs = d;
    final st = status.value;
    if (st.downSpeed > _peakDown) _peakDown = st.downSpeed;
    final pingBad = d >= 600 && d >= _baseMs * 3;
    final speedBad = _peakDown > 512 * 1024 && st.downSpeed < _peakDown ~/ 10;
    if (pingBad && (speedBad || d >= 1000)) {
      _slowChecks++;
    } else {
      _slowChecks = 0;
      return;
    }
    if (_slowChecks < 2) return;
    final now = DateTime.now();
    if (_lastSwitchAt != null && now.difference(_lastSwitchAt!).inMinutes < 5) return;
    _lastSwitchAt = now;
    _slowChecks = 0;
    _switching = true;
    note.value = 'سرعت اتصال افت کرد؛ در حال تغییر خودکار سرور...';
    ErrorCenter.banner('سرعت افت کرد؛ تغییر خودکار سرور...', error: false, seconds: 6);
    _alog('تغییر خودکار سرور به‌خاطر افت سرعت (پینگ ${d}ms، مبنا ${_baseMs}ms)');
    try {
      await _stopCore();
      _afterDisconnected();
      await Future.delayed(const Duration(milliseconds: 400));
      await connect(); // بهترین مسیر/سریع‌ترین کانفیگ با تست موازی
    } catch (_) {
    } finally {
      _switching = false;
    }
  }

  bool _reported = false;
  bool _connectSent = false;
  bool _connecting = false;
  bool _coreUp = false;
  bool _verified = false;
  bool _cancel = false;
  bool _procDead = false;
  String lastError = '';

  final List<String> attemptLog = [];

  String lastTarget = '';
  String _connId = '';
  /// beta73: برای لاگ دقیق پنل ادمین — موتور/مسیر استفاده‌شده، خروجی هسته و مدت اتصال
  String lastEngine = '';
  String lastCoreLog = '';
  int lastConnMs = 0;

  void _alog(String s) {
    final d = DateTime.now();
    String z(int n) => n.toString().padLeft(2, '0');
    var line = '${z(d.hour)}:${z(d.minute)}:${z(d.second)} $s'.replaceAll('\n', ' ');
    if (line.length > 260) line = line.substring(0, 260);
    attemptLog.add(line);
    if (attemptLog.length > 32) attemptLog.removeAt(0);
  }

  String targetLabel(Map<String, dynamic> cfg) {
    final link = '${cfg['link']}';
    var proto = 'unknown', tr = '', se = '';
    try {
      final info = parseLink(link);
      if (info.protocol.isNotEmpty) proto = info.protocol;
      if (info.transport.isNotEmpty) tr = '/${info.transport}';
      final sec = '${(info.outbound?['streamSettings'] as Map?)?['security'] ?? ''}';
      if (sec.isNotEmpty && sec != 'none') se = '/$sec';
    } catch (_) {}
    return '${cfgTitle(cfg)} | $proto$tr$se | ${Api.hostPortOf(link)} | ${cfg['id']}';
  }

  static String profileName(int p) => p == kShield ? 'ضد فیلتر Nexora' : 'سازگار (خام)';
  Timer? _cfgTimer;

  bool get supported => SimEnv.active || Platform.isAndroid || _desktop;

  static bool get _desktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// اندروید: sing-box پشت زنجیره‌ی SOCKS است و خود برنامه از VPN مستثناست؛ پس آی‌پی خروجی فقط از پروکسی محلی دیده می‌شود.
  bool _chain = false;

  /// پروکسی HTTP محلی برای خواندن آی‌پی خروجی (دسکتاپ، یا اندروید در حالت زنجیره‌ای)؛ null = درخواست عادی از داخل VPN.
  String? get exitProxy => (_desktop || _chain) ? '127.0.0.1:10809' : null;
  static String get _sep => Platform.pathSeparator;
  static String get _appDir => File(Platform.resolvedExecutable).parent.path;
  static String get _xrayDir => '$_appDir${_sep}xray';
  static String get _xrayExe => '$_xrayDir$_sep${Platform.isWindows ? 'xray.exe' : 'xray'}';
  static String _tmpFile(String name) => '${Directory.systemTemp.path}$_sep$name';

  Future<void>? _initF;

  Future<void> init() => _initF ??= _doInit();

  Future<void> _doInit() async {
    if (_ready) return;
    _ready = true;
    if (SimEnv.active) {
      Store.configs.addListener(_cfgChanged);
      _cfgTimer = Timer.periodic(const Duration(seconds: 3), (t) { if (_lowBattery && t.tick % 5 != 0) return; Api.pollConfigs(); });
      return;
    }
    WidgetsBinding.instance.addObserver(this);
    pingCache.onExpire = () => pingCacheRev.value++;
    await pingCache.load();
    pingCacheAt ??= pingCache.newestAt;
    pingCacheRev.value++;
    Store.configs.addListener(_cfgChanged);
    _cfgTimer = Timer.periodic(const Duration(seconds: 3), (t) { if (_lowBattery && t.tick % 5 != 0) return; Api.pollConfigs(); });
    unawaited(Cores.refresh());
    Timer.periodic(const Duration(seconds: 45), (t) { if (_lowBattery && t.tick % 4 != 0) return; Cores.refresh(); });
    RemoteSettings.start(); // تنظیمات همگام‌شده از اپ ادمین (کلید عمومی تونل، DoH، ...) بی‌صدا
    if (Platform.isAndroid) {
      // میانبر سریع نوار اعلان: دکمه‌ی قطع در نوتیفیکیشن foreground پلاگین هست؛
      // سمت بومی می‌تواند با کانال nexora/quick و متد toggle همین اتصال/قطع را صدا بزند.
      const MethodChannel('nexora/quick').setMethodCallHandler((call) async {
        if (call.method == 'toggle') {
          if (status.value.phase == Phase.on || _connecting) { await hardDisconnect(); } else { await connect(); }
        }
        return null;
      });
      await _android.init(_onAndroid);
    } else if (_desktop) {
      unawaited(_cleanupDesktopStartup());
      _registerDesktopExitHook();
    }
  }

  AppLifecycleListener? _exitListener;
  bool _exiting = false;
  bool _proxyApplied = false;

  /// دسکتاپ: با بستن پنجره (یا خروج از منوی سیستم) هسته‌ها بسته و پروکسی سیستم خاموش می‌شود؛
  /// وگرنه پروکسی روشن می‌ماند و اینترنت بعد از بستن برنامه قطع می‌شد.
  void _registerDesktopExitHook() {
    if (_exitListener != null) return;
    _exitListener = AppLifecycleListener(
      onExitRequested: () async {
        await shutdownForExit();
        return AppExitResponse.exit;
      },
      onDetach: () {
        unawaited(shutdownForExit());
      },
    );
  }

  /// بستن امن همه‌ی پردازش‌های هسته و برگرداندن پروکسی سیستم (حداکثر چند ثانیه)
  Future<void> shutdownForExit() async {
    if (!_desktop || _exiting) return;
    _exiting = true;
    try {
      _cancel = true;
      _tick?.cancel();
      _healthT?.cancel();
      _cfgTimer?.cancel();
      final p = _proc;
      final hadCore = p != null || _pingProcs.isNotEmpty;
      _proc = null;
      try {
        p?.kill();
      } catch (_) {}
      for (final q in _pingProcs.toList()) {
        try {
          q.kill();
        } catch (_) {}
      }
      await _killSb();
      if (_proxyApplied) {
        await _setProxy(false).timeout(const Duration(seconds: 6), onTimeout: () {});
      }
      if (Platform.isWindows && Store.autoTimezoneSync) {
        await Api.restoreWindowsTimezone().timeout(const Duration(seconds: 3), onTimeout: () {});
      }
      if (hadCore) {
        try {
          if (Platform.isWindows) {
            await Process.run('taskkill', ['/F', '/IM', 'xray.exe']);
          } else {
            await Process.run('pkill', ['-9', '-x', 'xray']);
          }
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _exiting = false;
    }
  }

  Future<void> _cleanupDesktopStartup() async {
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/F', '/IM', 'xray.exe']);
        await Process.run('taskkill', ['/F', '/IM', 'sing-box.exe']);
      } else {
        await Process.run('pkill', ['-9', '-x', 'xray']);
        await Process.run('pkill', ['-9', '-x', 'sing-box']);
      }
    } catch (_) {}
    await _setProxy(false);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) unawaited(RemoteSettings.refresh());
    if (!_connecting || _askingPermission || _settling) return;
    if (!Platform.isAndroid) return;
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      _leftApp = true;
      _cancel = true;
      note.value = 'از برنامه خارج شدی؛ اتصال لغو شد';
    }
  }

  String _cancelCode() => _leftApp ? 'left_app' : 'cancelled';

  static const List<String> _titles = [
    'ساخت تونل شخصی',
    'بررسی مسیر امن',
    'پینگ واقعی همه‌ی لوکیشن‌ها و انتخاب کمترین',
    'برقراری اتصال امن',
  ];

  void _resetSteps({bool exact = false}) {
    _clearSteps?.cancel();
    dnsResults.value = const [];
    pingResults.value = const [];
    final t = List<String>.from(_titles);
    if (exact) t[2] = 'تست پینگ لوکیشن انتخابی';
    steps.value = [for (final x in t) StepView(x, StepPhase.wait)];
  }

  void _step(int i, StepPhase st, [String detail = '']) {
    final l = List<StepView>.from(steps.value);
    if (i < 0 || i >= l.length) return;
    l[i] = StepView(l[i].title, st, detail);
    steps.value = l;
  }

  void _clearStepsLater(int seconds) {
    _clearSteps?.cancel();
    _clearSteps = Timer(Duration(seconds: seconds), () {
      if (!_connecting) {
        steps.value = const [];
        dnsResults.value = const [];
        pingResults.value = const [];
      }
    });
  }

  List<String> _dnsXray() => [for (final r in _dns.where((e) => e.ok)) r.xray];

  void _onAndroid(String state, int up, int down, int upSpeed, int downSpeed, String duration) {
    if (state == 'CONNECTED') {
      if (_connecting && !_verified) {
        _coreUp = true;
        return;
      }
      status.value = VpnStatus(Phase.on,
          up: up, down: down, upSpeed: upSpeed, downSpeed: downSpeed, seconds: _parseDuration(duration));
      if (!_connecting && !_reported) _afterConnected(Store.config.value);
    } else if (state == 'CONNECTING') {
      if (status.value.phase != Phase.on) status.value = const VpnStatus(Phase.connecting);
    } else {
      if (_connecting) {
        _coreUp = false;
        return;
      }
      if (_recovering) return;
      if (_reported && status.value.phase == Phase.on && !_cancel && _keepAlive && _canRecover()) {
        unawaited(_recover('هسته‌ی اتصال ناگهانی بسته شد'));
        return;
      }
      if (_reported && status.value.phase == Phase.on && !_cancel) _warnDisconnect('هسته‌ی اتصال ناگهانی بسته شد');
      _afterDisconnected();
    }
  }

  /// اتصالی که خودش پرید (نه با دکمه‌ی قطع) دوباره وصل می‌شود؛ حداکثر ۳ بار در هر ۱۰ دقیقه.
  Future<void> _recover(String why) async {
    if (_recovering) return;
    _recovering = true;
    _warnDisconnect(why);
    _recoverAt.add(DateTime.now());
    try {
      await _stopCore();
      _afterDisconnected();
      await Future.delayed(const Duration(milliseconds: 500));
      await connect();
      _alog('اتصال مجدد خودکار ($why)');
    } catch (_) {
    } finally {
      _recovering = false;
    }
  }

  /// بعد از دو شکست پشت‌سرهم بررسی سلامت: با پینگ واقعی مطمئن می‌شویم تونل واقعاً مرده است (نه فقط سرویس موقعیت‌یاب) و بعد وصل مجدد.
  Future<void> _verifyDeadThenRecover() async {
    if (_recovering || !_keepAlive || !_reported) return;
    var ok = 0;
    for (var i = 0; i < 2; i++) {
      if (await _oneTunnelDelay() > 0) ok++;
      if (!_reported) return;
    }
    if (ok > 0) {
      _healthFails = 0;
      health.value = 1;
      return;
    }
    if (_canRecover() && status.value.phase == Phase.on) unawaited(_recover('تونل جواب نمی‌دهد'));
  }

  void _onProcExit() {
    if (_recovering) return;
    if (_keepAlive && _canRecover() && !_cancel) {
      unawaited(_recover('پردازش هسته بسته شد'));
    } else {
      if (!_cancel && _reported) _warnDisconnect('پردازش هسته بسته شد');
      _stopWindowsState();
    }
  }

  /// مرحله‌ی تثبیت: تا ~۱۰ ثانیه از شروع اتصال، هر ~۱.۵ ثانیه یک پینگ واقعی از داخل تونل.
  /// اگر هیچ‌کدام جواب ندهد (و حداقل دو تلاش شده باشد) اتصال پایدار حساب نمی‌شود.
  Future<String?> _settle(Stopwatch sw) async {
    _settling = true;
    try {
      note.value = 'در حال برقراری اتصال...';
      final wasUp = _coreUp;
      var okN = 0;
      var failN = 0;
      while (sw.elapsedMilliseconds < kConnectMinMs) {
        if (_cancel) return _cancelCode();
        if (_desktop && _procDead) return 'core_failed';
        if (Platform.isAndroid && wasUp && !_coreUp) return 'core_failed';
        final left = kConnectMinMs - sw.elapsedMilliseconds;
        final d = await _oneTunnelDelay().timeout(Duration(milliseconds: min(4000, max(800, left))), onTimeout: () => -1);
        if (d > 0) {
          okN++;
        } else {
          failN++;
        }
        final rest = kConnectMinMs - sw.elapsedMilliseconds;
        if (rest <= 0) break;
        await Future.delayed(Duration(milliseconds: min(rest, 1200)));
      }
      if (_cancel) return _cancelCode();
      _alog('تثبیت اتصال: $okN پینگ موفق / $failN ناموفق (${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s)');
      if (okN == 0 && failN >= 2) return 'no_internet';
      return null;
    } finally {
      _settling = false;
    }
  }

  int _parseDuration(String d) {
    final p = d.split(':').map((e) => int.tryParse(e) ?? 0).toList();
    if (p.length == 3) return p[0] * 3600 + p[1] * 60 + p[2];
    if (p.length == 2) return p[0] * 60 + p[1];
    return int.tryParse(d) ?? 0;
  }

  String _newSession() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// یک نمونه‌ی پینگ واقعی از داخل تونل: روی اندروید با هسته‌ی Xray (getConnectedServerDelay)، در غیر این صورت درخواست
  /// HTTP کامل از راه پراکسی محلی (دسکتاپ/زنجیره‌ای) یا مستقیم از داخل VPN. ‑۱ یعنی شکست.
  Future<int> _oneTunnelDelay() async {
    if (Platform.isAndroid && !_chain) {
      final d = await _android.connectedDelay();
      if (Api.validPing(d)) return d;
    }
    final px = exitProxy;
    final d = px != null ? await Api.delayVia(px, timeoutSec: 4) : await Api.reachMs(timeout: 4);
    return Api.validPing(d) ? d : -1;
  }

  /// سنجش پینگ واقعی لوکیشن متصل: تا ۴ تلاش، میانه‌ی حداکثر ۳ جواب موفق.
  /// اولین جواب موفق فوراً نمایش داده می‌شود و بعد با میانه دقیق‌تر می‌شود.
  /// [silent] = true: عدد قبلی تا رسیدن عدد جدید می‌ماند (برای سنجش دوباره‌ی دستی).
  Future<void> measureConnected({bool silent = false}) async {
    final my = ++_msEpoch;
    if (!silent) connectedMs.value = 0;
    final ok = <int>[];
    for (var i = 0; i < 4 && ok.length < 3; i++) {
      if (my != _msEpoch || (status.value.phase != Phase.on && !_reported)) return;
      if (i > 0) await Future.delayed(const Duration(milliseconds: 150));
      final d = await _oneTunnelDelay();
      if (my != _msEpoch) return;
      if (d > 0) {
        ok.add(d);
        final sorted = List<int>.from(ok)..sort();
        connectedMs.value = sorted[sorted.length ~/ 2];
      }
    }
    if (my != _msEpoch) return;
    if (ok.isEmpty) {
      if (!silent || connectedMs.value <= 0) connectedMs.value = -1;
      _alog('پینگ واقعی لوکیشن متصل: ناموفق');
    } else {
      _alog('پینگ واقعی لوکیشن متصل: ${connectedMs.value}ms (${ok.join(', ')})');
    }
  }

  Future<void> _afterConnected(Map<String, dynamic>? cfg) async {
    if (_reported) return;
    _reported = true;
    unawaited(measureConnected());
    if (cfg != null) {
      final info = parseLink('${cfg['link']}');
      _protocol = info.protocol;
      _transport = info.transport;
    }
    _session = _newSession();
    await Future.delayed(const Duration(milliseconds: 500));
    if (!_reported) return;
    var g = await Api.geo(proxy: exitProxy);

    for (var i = 0; i < 4 && _reported && g != null && g.code.toUpperCase() == 'IR' && cfg != null && '${cfg['code'] ?? ''}'.toUpperCase() != 'IR'; i++) {
      await Future.delayed(const Duration(milliseconds: 1500));
      g = await Api.geo(proxy: exitProxy, attempts: 1) ?? g;
    }
    if (!_reported) return;
    geo.value = g;
    if (Store.personalTunnel) {
      final rep = await PersonalTunnel.verify(proxy: exitProxy, attempts: 1);
      if (!_reported) return;
      _alog('تونل شخصی: ${rep.text}');
    }
    _healthFails = g == null ? 1 : 0;
    health.value = 1;
    _healthT?.cancel();
    _healthT = Timer.periodic(Duration(seconds: _lowBattery ? 60 : 25), (_) async {
      if (!_reported || status.value.phase != Phase.on) return;
      final r = await Api.geo(proxy: exitProxy, attempts: 1);
      if (!_reported) return;
      if (r == null) {
        _healthFails++;
        if (_healthFails >= 2) {
          health.value = 2;
          unawaited(_verifyDeadThenRecover());
        }
      } else {
        _healthFails = 0;
        health.value = 1;
        if (geo.value == null) geo.value = r;
      }
    });
    _baseMs = 0;
    _slowChecks = 0;
    _peakDown = 0;
    _speedT?.cancel();
    _speedT = Timer.periodic(Duration(seconds: _lowBattery ? 45 : 15), (_) => unawaited(_speedCheck()));
    if (g == null) _retryGeo();
    await Api.event({
      'type': 'connect',
      'session': _session,
      'configId': cfg == null ? '' : '${cfg['id']}',
      'protocol': _protocol,
      'transport': _transport,
      'country': g?.country ?? '',
    });
    _connectSent = true;
    if (Platform.isWindows && Store.autoTimezoneSync) {
      unawaited(Api.syncWindowsTimezone(g?.code ?? (cfg == null ? '' : '${cfg['code'] ?? ''}')));
    }
    _ping?.cancel();
    _alerted = false;
    _remindDone = false;
    _capDone = false;
    if (Store.getBool('haptic', true)) HapticFeedback.mediumImpact();
    _ping = Timer.periodic(Duration(seconds: _lowBattery ? 180 : 60), (_) {
      final st = status.value;
      Api.event({'type': 'ping', 'session': _session, 'up': st.up, 'down': st.down, 'seconds': st.seconds});
      _applyLimits(st);
    });
  }

  bool _alerted = false;
  bool _remindDone = false;
  bool _capDone = false;

  void _applyLimits(VpnStatus st) {
    if (st.phase != Phase.on) return;
    final h = Store.autoOffHours;
    if (h > 0 && st.seconds >= h * 3600) {
      if (Store.getBool('advNotif', true)) note.value = 'اتصال بعد از $h ساعت، طبق تنظیمات قطع شد';
      disconnect();
      return;
    }
    final mb = Store.usageAlertMb;
    if (mb > 0 && !_alerted && (st.up + st.down) >= mb * 1048576) {
      _alerted = true;
      if (Store.getBool('advNotif', true)) note.value = 'مصرف این اتصال به ${fmtBytes(mb * 1048576)} رسید';
    }
    final rh = Store.getInt('remind_h', 0);
    if (rh > 0 && !_remindDone && st.seconds >= rh * 3600) {
      _remindDone = true;
      if (Store.getBool('advNotif', true)) note.value = 'حدود $rh ساعت است که وصل هستی';
    }
    final cap = Store.getInt('total_cap_gb', 0);
    if (cap > 0 && !_capDone && (Store.statUp + Store.statDown + st.up + st.down) >= cap * 1073741824) {
      _capDone = true;
      if (Store.getBool('advNotif', true)) note.value = 'مصرف کل این دستگاه به $cap گیگابایت رسید';
    }
  }

  Future<void> _retryGeo() async {
    for (var i = 0; i < 6 && _reported && geo.value == null; i++) {
      await Future.delayed(const Duration(seconds: 6));
      if (!_reported || geo.value != null) return;
      final g = await Api.geo(proxy: exitProxy, attempts: 1);
      if (!_reported) return;
      if (g != null) {
        geo.value = g;
        _healthFails = 0;
        health.value = 1;
      }
    }
  }

  void _cfgChanged() {
    final id = _connId;
    if (id.isEmpty || status.value.phase != Phase.on) return;
    if (Store.configs.value.any((c) => '${c['id']}' == id)) {
      _cfgGone = false;
      return;
    }
    if (_cfgGone) return;
    // لیست ممکن است لحظه‌ای ناقص برسد (خطای شبکه‌ی همگام‌سازی)؛ فقط اگر ۲۰ ثانیه بعد هم کانفیگ نبود قطع می‌شود
    _cfgGone = true;
    Timer(const Duration(seconds: 20), () {
      _cfgGone = false;
      if (_connId != id || status.value.phase != Phase.on) return;
      if (Store.configs.value.any((c) => '${c['id']}' == id)) return;
      note.value = 'این کانفیگ توسط ادمین حذف شد؛ اتصال قطع شد';
      disconnect();
    });
  }

  void _afterDisconnected() {
    _chain = false;
    if (_connectSent && Store.getBool('haptic', true)) HapticFeedback.heavyImpact();
    _connId = '';
    unawaited(_killSb());
    final s = status.value;
    if (_connectSent) {
      unawaited(Store.addUsage(s.up, s.down, s.seconds));
      Api.event({'type': 'disconnect', 'session': _session, 'up': s.up, 'down': s.down, 'seconds': s.seconds});
    }
    _reported = false;
    _connectSent = false;
    _ping?.cancel();
    _tick?.cancel();
    _healthT?.cancel();
    _speedT?.cancel();
    health.value = 0;
    _msEpoch++;
    connectedMs.value = 0;
    status.value = VpnStatus.idle;
    geo.value = null;
  }

  Future<String?> _simConnect(bool allServers) async {
    if (_connecting) return 'busy';
    final list = DirectEngine.active ? <Map<String, dynamic>>[DirectEngine.cfg] : List<Map<String, dynamic>>.from(Store.configs.value);
    if (list.isEmpty) return 'no_config';
    _connecting = true;
    _cancel = false;
    lastError = '';
    attemptLog.clear();
    _resetSteps(exact: false);
    health.value = 0;
    connectedMs.value = -1;
    status.value = const VpnStatus(Phase.connecting);
    unawaited(_captureHome());
    try {
      for (var i = 0; i < 40 && !_cancel; i++) {
        await Future.delayed(const Duration(milliseconds: 250));
      }
      if (_cancel) {
        status.value = VpnStatus.idle;
        return 'cancelled';
      }
      final sc = SimEnv.scenario.value;
      if (sc == 1 || sc == 3) {
        status.value = VpnStatus.idle;
        return sc == 3 ? 'no_valid_ping' : 'error';
      }
      final cfg = list.first;
      final code = '${cfg['code'] ?? ''}'.toUpperCase();
      geo.value = Geo('203.0.113.${10 + list.length}', targetLabel(cfg), code.length == 2 ? code : 'DE');
      _reported = true;
      var secs = 0;
      final rnd = Random();
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        secs++;
        final bad = SimEnv.scenario.value == 2;
        final d = bad ? 0 : 200000 + rnd.nextInt(2200000);
        final u = bad ? 0 : 40000 + rnd.nextInt(500000);
        final o = status.value;
        status.value = VpnStatus(Phase.on, up: o.up + u, down: o.down + d, upSpeed: u, downSpeed: d, seconds: secs);
      });
      status.value = const VpnStatus(Phase.on);
      health.value = sc == 2 ? 2 : 1;
      return null;
    } finally {
      _connecting = false;
    }
  }

  Future<String?> connect({bool allServers = false}) async {
    if (SimEnv.active) return _simConnect(allServers);
    if (_connecting) return 'busy';
    if (!supported) return 'unsupported';
    final list = DirectEngine.active
        ? <Map<String, dynamic>>[DirectEngine.cfg]
        : (allServers ? List<Map<String, dynamic>>.from(Store.configs.value) : Store.candidates());
    if (list.isEmpty) return 'no_config';
    final exact = DirectEngine.active;
    _failed.clear();
    await init();
    if (!_recovering) _stopRequested = false;
    _connecting = true;
    _verified = false;
    _coreUp = false;
    _cancel = false;
    _leftApp = false;
    lastError = '';
    attemptLog.clear();
    lastTarget = '';
    lastEngine = '';
    lastCoreLog = '';
    lastConnMs = 0;
    _msEpoch++;
    connectedMs.value = 0;
    _resetSteps(exact: exact);
    _alog('شروع اتصال خودکار • ${list.length} کانفیگ');
    health.value = 0;
    status.value = const VpnStatus(Phase.connecting);
    unawaited(_captureHome());
    var err = 'error';
    final swAll = Stopwatch()..start();
    try {
      // Hysteria / TUIC / WireGuard مستقیم وصل می‌شوند؛ نیازی به تونل شخصی، تست DNS و تست پینگ جداگانه ندارند.
      final direct = list.every(_isDirectCfg);
      final pre = direct ? null : await _prepare();
      if (pre != null) {
        err = pre;
      } else {
        String? rr;
        for (var round = 0; round < 3; round++) {
          rr = direct ? await _connectDirect(list) : (exact ? await _connectExact(list.first) : await _connectBest(list));
          if (rr != null) break;
          rr = await _settle(Stopwatch()..start());
          if (rr == null && _cancel) rr = _cancelCode();
          if (rr == null) break;
          await _stopCore();
          _afterDisconnected();
          if (_cancel || exact || direct) break;
          _failed.add(_connId);
          pingCache.remove(_connId);
        }
        if (rr == null) {
          _verified = true;
          if (Platform.isAndroid) {
            health.value = 1;
            status.value = const VpnStatus(Phase.on);
          }
          _clearStepsLater(2);
          return null;
        }
        err = rr;
      }
    } catch (e) {
      lastError = '$e';
      err = 'error';
    } finally {
      _connecting = false;
      note.value = '';
    }
    await _stopCore();
    status.value = VpnStatus.idle;
    _clearStepsLater(5);
    // حالت اضطراری (پیش‌فرض روشن): تا وصل شدن، با مکث افزایشی دوباره تلاش می‌شود؛
    // قطع دستی کاربر (_stopRequested) یا خطای قطعی (بدون کانفیگ/دسترسی) آن را متوقف می‌کند.
    if (_emergency && !_stopRequested && !_cancel &&
        !const {'no_config', 'unsupported', 'cancelled', 'permission', 'busy'}.contains(err)) {
      note.value = 'حالت اضطراری: تلاش دوباره برای اتصال...';
      _alog('حالت اضطراری: تلاش مجدد بعد از خطای $err');
      await Future.delayed(const Duration(seconds: 5));
      if (!_stopRequested && status.value.phase == Phase.off) {
        return connect(allServers: allServers);
      }
    }
    return err;
  }

  bool _isDirectCfg(Map<String, dynamic> cfg) {
    try {
      final pi = parseLink('${cfg['link']}');
      return pi.engine == 'singbox' || pi.protocol == 'direct';
    } catch (_) {
      return false;
    }
  }

  /// اتصال مستقیم: بدون تونل شخصی/DNS/پینگ؛ کانفیگ‌ها به ترتیب (اول کمترین پینگ کش‌شده) امتحان می‌شوند.
  Future<String?> _connectDirect(List<Map<String, dynamic>> all) async {
    final list = List<Map<String, dynamic>>.from(all);
    int pg(Map<String, dynamic> c) {
      final v = pingCache['${c['id']}'] ?? -1;
      return Api.validPing(v) ? v : 1 << 30;
    }

    list.sort((a, b) => pg(a).compareTo(pg(b)));
    for (var i = 0; i < 4; i++) {
      if (i < steps.value.length) _step(i, StepPhase.done);
    }
    _step(3, StepPhase.run, 'در حال اتصال...');
    var err = 'timeout';
    for (final cfg in list.take(8)) {
      if (_cancel) return _cancelCode();
      final r = await _attempt(cfg);
      if (_cancel) {
        await _stopCore();
        return _cancelCode();
      }
      if (r == null) {
        await Store.setConfig(cfg);
        _connId = '${cfg['id']}';
        _step(3, StepPhase.done, 'متصل شد');
        unawaited(_afterConnected(cfg));
        return null;
      }
      err = r;
      if (r == 'permission' || r == 'no_core' || r == 'core_missing') {
        _step(3, StepPhase.fail, _shortErr(r));
        return r;
      }
      await _stopCore();
    }
    _step(3, StepPhase.fail, _shortErr(err));
    return err;
  }

  Future<String?> _prepare() async {
    if (Platform.isAndroid) {
      // مثل Parham Ray: هیچ آماده‌سازی قبل از اتصال (بدون تست DNS و بدون تونل شخصی) تا اتصال فوری شروع شود
      _dns = const [];
      _step(0, StepPhase.done, 'اتصال فوری');
      _step(1, StepPhase.done, 'اتصال مستقیم رمزنگاری‌شده');
      return null;
    }
    if (Store.personalTunnel) PersonalTunnel.startReal();
    if (!Store.personalTunnel) {
      _dns = const [];
      _step(0, StepPhase.done, 'تونل شخصی خاموش است');
      _step(1, StepPhase.done, 'اتصال مستقیم رمزنگاری‌شده');
      return null;
    }
    // تونل شخصی = همین کانفیگی که کاربر انتخاب کرده؛ ترافیک از راه آی‌پی/سرور همان کانفیگ می‌رود (بدون سرور و کلید جدا)
    _step(0, StepPhase.run, 'در حال آماده‌سازی تونل شخصی...');
    if (_cancel) return _cancelCode();
    _step(0, StepPhase.done, 'تونل شخصی از راه کانفیگ انتخابی');

    _step(1, StepPhase.run, 'در حال بررسی مسیر امن...');
    note.value = 'در حال برقراری اتصال...';
    final found = <DnsResult>[];
    try {
      final probing = DnsProbe.probeAll(onResult: (r) {
        dnsResults.value = [...dnsResults.value, r];
        if (r.ok) found.add(r);
      });
      final firstOk = Completer<void>();
      unawaited(probing.then((_) {
        if (!firstOk.isCompleted) firstOk.complete();
      }).catchError((_) {
        if (!firstOk.isCompleted) firstOk.complete();
      }));

      final sw = Stopwatch()..start();
      while (!firstOk.isCompleted && sw.elapsedMilliseconds < 900 && !_cancel) {
        await Future.delayed(const Duration(milliseconds: 40));
        if (found.isNotEmpty && sw.elapsedMilliseconds > 120) break;
      }
    } catch (e) {
      _alog('تست DNS خطا داد؛ ادامه بدون DNS: ${'$e'.length > 80 ? '$e'.substring(0, 80) : e}');
    }
    if (_cancel) return _cancelCode();
    final ok = List<DnsResult>.from(found)..sort((a, b) => a.ms.compareTo(b.ms));
    if (ok.isEmpty) {

      _dns = const [];
      _alog('هیچ DNS رمزنگاری‌شده‌ای جواب نداد؛ اتصال با DNS پیش‌فرض');
      _step(1, StepPhase.done, 'مسیر امن جواب نداد • اتصال مستقیم رمزنگاری‌شده');
      return null;
    }
    _dns = ok;
    _step(1, StepPhase.done, 'کمترین پینگ: ${ok.first.ms}ms');
    return null;
  }

  static String _shortErr(String r) {

    return 'اتصال برقرار نشد';
  }

  Future<String?> _connectExact(Map<String, dynamic> cfg) async {
    final id = '${cfg['id']}';
    var title = cfgTitle(cfg);
    // اتصال فوری مثل v2rayNG: قبل از اتصال هیچ پینگی گرفته نمی‌شود (پینگ بعداً در پس‌زمینه)
    const ms = -1;
    const valid = false;
    _step(2, StepPhase.done, 'اتصال فوری');
    _step(3, StepPhase.run, 'در حال اتصال...');
    var err = 'timeout';
    for (var k = 0; k < 1; k++) {
      if (_cancel) return _cancelCode();
      note.value = valid ? 'اتصال با پینگ ${ms}ms' : 'در حال برقراری اتصال...';
      final r = await _attempt(cfg);
      if (_cancel) {
        await _stopCore();
        return _cancelCode();
      }
      if (r == null) {
        await Store.setConfig(cfg);
        _connId = id;
        _step(3, StepPhase.done, valid ? 'متصل شد • پینگ ${ms}ms' : 'متصل شد');
        unawaited(_afterConnected(cfg));
        return null;
      }
      err = r;
      if (r == 'permission' || r == 'no_core') {
        _step(3, StepPhase.fail, r == 'permission' ? 'دسترسی VPN داده نشد' : 'هسته اتصال پیدا نشد');
        return r;
      }
      await _stopCore();
    }
    _step(3, StepPhase.fail, _shortErr(err));
    return err;
  }

  final Set<String> _failed = <String>{};

  Future<int> _tcpMs(Map<String, dynamic> cfg) async {
    try {
      final o = parseLink('${cfg['link']}').outbound;
      if (o == null) return -2;
      final net = '${(o['streamSettings'] as Map?)?['network'] ?? 'tcp'}';
      if (const ['kcp', 'mkcp', 'quic', 'hysteria'].contains(net)) return -2;
      final se = o['settings'] as Map;
      final first = ((se['vnext'] ?? se['servers']) as List).first as Map;
      final sw = Stopwatch()..start();
      final sock = await Socket.connect('${first['address']}', int.parse('${first['port']}'), timeout: const Duration(milliseconds: 1200));
      sock.destroy();
      return sw.elapsedMilliseconds;
    } on SocketException {
      return -1;
    } catch (_) {
      return -2;
    }
  }

  Future<String?> _connectBest(List<Map<String, dynamic>> all) async {
    final list = all.where((c) => !_failed.contains('${c['id']}')).toList();
    if (list.isEmpty) return 'timeout';
    _cacheUsed = true;
    _step(2, StepPhase.run, 'در حال پیدا کردن سریع‌ترین مسیر...');
    final good = <MapEntry<Map<String, dynamic>, int>>[];
    final at = pingCacheAt;
    if (at != null && DateTime.now().difference(at).inMinutes < 10) {
      for (final c in list) {
        final ms = pingCache['${c['id']}'] ?? -1;
        if (Api.validPing(ms)) good.add(MapEntry(c, ms));
      }
    }
    if (good.isEmpty) {
      final tcp = await Future.wait(list.map(_tcpMs));
      if (_cancel) return _cancelCode();
      int rank(int i) => tcp[i] == -2 ? 100000 : tcp[i];
      final order = [for (var i = 0; i < list.length; i++) if (tcp[i] != -1) i]..sort((a, b) => rank(a).compareTo(rank(b)));
      var next = 0;
      Future<void> worker() async {
        while (!_cancel && good.length < 5 && next < order.length) {
          final c = list[order[next++]];
          final ms = await relayPing('${c['link']}', id: '${c['id']}');
          if (Api.validPing(ms)) good.add(MapEntry(c, ms));
        }
      }

      await Future.wait([for (var k = 0; k < (Platform.isAndroid ? 12 : 20); k++) worker()]);
      if (_cancel) return _cancelCode();
    }
    good.sort((a, b) => a.value.compareTo(b.value));
    if (good.isEmpty) {
      _step(2, StepPhase.fail, 'مسیر سالمی پیدا نشد');
      return 'timeout';
    }
    _step(2, StepPhase.done, 'سریع‌ترین: ${good.first.value}ms');
    _step(3, StepPhase.run, 'در حال اتصال...');
    var err = 'timeout';
    for (final e in good.take(5)) {
      if (_cancel) return _cancelCode();
      final r = await _attempt(e.key);
      if (_cancel) {
        await _stopCore();
        return _cancelCode();
      }
      if (r == null) {
        await Store.setConfig(e.key);
        _connId = '${e.key['id']}';
        _step(3, StepPhase.done, 'متصل شد • پینگ ${e.value}ms');
        unawaited(_afterConnected(e.key));
        return null;
      }
      err = r;
      if (r == 'permission' || r == 'no_core') break;
      _failed.add('${e.key['id']}');
      await _stopCore();
    }
    _step(3, StepPhase.fail, _shortErr(err));
    return err;
  }

  Future<void> startBackgroundPing({bool force = false}) async {
    if (_bgPinging || _connecting || !supported) return;

    final list = DirectEngine.active ? <Map<String, dynamic>>[DirectEngine.cfg] : List<Map<String, dynamic>>.from(Store.candidates());
    if (list.isEmpty) return;
    if (!force && list.every((c) => pingCache.containsKey('${c['id']}'))) return; // نتایج تا ۴ ساعت معتبرند
    _bgPinging = true;
    try {
      await init();
      var next = 0;
      Future<void> worker() async {
        while (!_connecting) {
          final i = next++;
          if (i >= list.length) return;
          final c = list[i];
          await relayPing('${c['link']}', id: '${c['id']}');
        }
      }

      await Future.wait([for (var k = 0; k < 8; k++) worker()]);
      pingCacheAt = DateTime.now();
      pingCacheRev.value++;
    } catch (_) {
    } finally {
      _bgPinging = false;
    }
  }

  void cancelPings() {
    _pingEpoch++;
    for (final p in _pingProcs.toList()) {
      try {
        p.kill();
      } catch (_) {}
    }
    _pingProcs.clear();
  }

  Future<int> relayPing(String link, {String? id}) async {
    await init();
    if (SimEnv.active) {
      await Future.delayed(Duration(milliseconds: 250 + link.hashCode.abs() % 700));
      final ms = SimEnv.scenario.value == 3 ? -1 : 55 + link.hashCode.abs() % 260;
      if (id != null) pingCache[id] = ms;
      return ms;
    }
    final info = parseLink(link);
    final nativeOnly = info.outbound == null && info.engine == 'xray' && Platform.isAndroid && _android.nativeParsable(link);
    if (info.outbound == null && !nativeOnly) {
      if (id != null) pingCache[id] = -1;
      return -1;
    }

    if (!Cores.allows(link)) {
      if (id != null) pingCache[id] = -1;
      return -1;
    }
    final epoch = _pingEpoch;
    await _pingSem.acquire();
    if (epoch != _pingEpoch) {
      _pingSem.release();
      return -1;
    }
    var ms = -1;
    final useGate = Platform.isAndroid && info.engine == 'xray';
    var gated = false;
    try {
      if (useGate) {
        await _v2Gate.acquire();
        gated = true;
        if (epoch != _pingEpoch) return -1;
      }

      final Future<int> f;
      if (info.engine != 'xray') {

        f = (_desktop || Platform.isAndroid) && info.engine == 'singbox' ? _sbDelay(link) : Future<int>.value(-1);
      } else {

        f = Platform.isAndroid ? _android.delay(link, info.outbound, dns: Store.v2rayngCore ? const <String>[] : _dnsXray()) : (_desktop ? _winDelay(link) : Future<int>.value(-1));
      }

      ms = await f.timeout(Duration(seconds: useGate ? 28 : 14), onTimeout: () => -1);
    } catch (_) {
      ms = -1;
    } finally {
      if (gated) _v2Gate.release();
      _pingSem.release();
    }
    if (epoch != _pingEpoch) return -1;
    if (id != null) {
      pingCache[id] = ms;
      pingCacheRev.value++;
    }
    return ms;
  }

  Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final p = s.port;
    await s.close();
    return p;
  }

  Future<int> _winDelay(String link) async {
    final exe = _xrayExe;
    if (!File(exe).existsSync()) return -1;
    final epoch = _pingEpoch;
    await _winSem.acquire();
    Process? p;
    File? f;
    try {
      if (epoch != _pingEpoch) return -1;
      final hp = await _freePort();
      final sp = await _freePort();
      final ap = await _freePort();
      final conf = buildXrayConfig(link, httpPort: hp, socksPort: sp, apiPort: ap, profile: 2);
      if (conf == null) return -1;
      f = File(_tmpFile('nexora_ping_${hp}_${DateTime.now().microsecondsSinceEpoch}.json'));
      await f.writeAsString(jsonEncode(conf));
      p = await Process.start(exe, ['run', '-c', f.path], workingDirectory: _xrayDir);
      _pingProcs.add(p);
      p.stdout.listen((_) {});
      p.stderr.listen((_) {});
      var up = false;
      for (var i = 0; i < 70; i++) {
        if (epoch != _pingEpoch) return -1;
        try {
          final s = await Socket.connect('127.0.0.1', hp, timeout: const Duration(milliseconds: 150));
          s.destroy();
          up = true;
          break;
        } catch (_) {
          await Future.delayed(const Duration(milliseconds: 40));
        }
      }
      if (!up) return -1;
      return await Api.delayVia('127.0.0.1:$hp');
    } catch (_) {
      return -1;
    } finally {
      if (p != null) _pingProcs.remove(p);
      p?.kill();
      try {
        f?.deleteSync();
      } catch (_) {}
      _winSem.release();
    }
  }

  Future<String?> _attempt(Map<String, dynamic> cfg) async {
    lastTarget = targetLabel(cfg);
    _alog('شروع اتصال به: $lastTarget');
    final sw = Stopwatch()..start();
    try {
      final inf = parseLink('${cfg['link']}');
      lastEngine = inf.engine == 'singbox' ? 'sing-box (${inf.protocol})' : DirectEngine.isLink('${cfg['link']}') ? 'direct' : 'xray (V2rayNG)';
    } catch (_) {
      lastEngine = 'xray (V2rayNG)';
    }
    final r = await _attemptCore(cfg);
    lastConnMs = sw.elapsedMilliseconds;
    final t = '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s';
    _alog(r == null ? 'نتیجه: متصل شد ($t)' : 'نتیجه: ناموفق [$r] ${connReasonFa(r)} ($t)');
    return r;
  }

  /// کانفیگی که فقط هسته‌ی بومی V2rayNG می‌فهمد (outbound ما ندارد) هم قابل افزودن و اتصال است
  bool canNativeParse(String link) => Platform.isAndroid && _android.nativeParsable(link);

  Future<String?> _attemptCore(Map<String, dynamic> cfg) async {
    final link = '${cfg['link']}';
    final info = parseLink(link);
    final nativeOnly = info.outbound == null && info.engine == 'xray' && Platform.isAndroid && _android.nativeParsable(link);
    if (info.outbound == null && !nativeOnly) return 'bad_link';
    _protocol = info.protocol;
    _transport = info.transport;
    if (!Cores.allows(link)) return 'core_disabled';
    if (info.engine == 'amneziawg') return 'awg_unsupported';
    _chain = false;
    final ptOn = Store.personalTunnel && !DirectEngine.isLink(link) && !(Platform.isAndroid && info.engine == 'xray');
    PersonalTunnel.applied = <String>[];
    if (ptOn) {
      // «تونل شخصی»: آی‌پی واقعی قبل از اتصال + آی‌پی سرور کانفیگ با DoH (DNS آلوده‌ی فیلترینگ دور زده می‌شود)
      note.value = 'در حال برقراری اتصال...';
      if (Platform.isAndroid && info.engine == 'xray') {
        // تونل نیمه‌باز جلسه‌ی قبلی آی‌پی واقعی را آلوده می‌کرد (آی‌پی «واقعی» برابر آی‌پی سرور می‌شد)؛ پیش از ثبت آی‌پی واقعی قطعش کن
        await _android.stop();
        await Future.delayed(const Duration(milliseconds: 200));
        if (_cancel) return _cancelCode();
        PersonalTunnel.startReal();
      }
      await PersonalTunnel.resolveServer(link);
      if (_cancel) return _cancelCode();
      if (PersonalTunnel.realIp.isNotEmpty) _alog('تونل شخصی: آی‌پی واقعی شما قبل از اتصال ${PersonalTunnel.realIp}');
      if (PersonalTunnel.serverIp.isNotEmpty && PersonalTunnel.serverIp != PersonalTunnel.serverHost) {
        _alog('تونل شخصی: آی‌پی سرور ${PersonalTunnel.serverHost} ← ${PersonalTunnel.serverIp} (DoH)');
      }
    }
    if (info.engine != 'xray') {
      if (info.engine == 'singbox' && Platform.isAndroid) return _attemptSingboxAndroid(cfg, link);
      if (info.engine == 'singbox' && _desktop) return _attemptSingbox(link, ptOn ? 4 : 0);
      return 'core_missing';
    }
    if (Platform.isAndroid) {
      // Android Xray follows the Parham Ray path: parse the original link/JSON and do not
      // rewrite it through NEXORA DNS, outbound, stealth, or routing profiles.
      return _attemptAndroidXray(cfg, link, ptOn);
    }
    return _attemptWindows(link);
  }

  Future<String?> _attemptAndroidXray(Map<String, dynamic> cfg, String link, bool ptOn) async {
      const pn = 'Parham Ray';
      if (_cancel) return _cancelCode();
      note.value = 'در حال برقراری اتصال...';
      _coreUp = false;
      bool ok;
      _askingPermission = true;
      try {
        ok = await _android.start(link, cfgTitle(cfg), null, dns: const <String>[], profile: 0);
      } finally {
        await Future.delayed(const Duration(milliseconds: 100));
        _askingPermission = false;
      }
      if (AndroidVpn.lastNote.isNotEmpty) _alog('روش «$pn»: ${AndroidVpn.lastNote}');
      if (!ok) {
        if (AndroidVpn.lastFail == 'permission') {
          _alog('روش «$pn»: دسترسی VPN داده نشد');
          return 'permission';
        }
        lastError = AndroidVpn.lastError;
        _alog('روش «$pn»: خطای هسته • ${AndroidVpn.lastError}');
        return 'core_failed';
      }
      if (!await _waitOn(const Duration(seconds: 8))) {
        _alog('روش «$pn»: هسته تا ۸ ثانیه بالا نیامد');
        return 'timeout';
      }

      // پینگ واقعی از داخل تونل (مثل Parham Ray: getConnectedServerDelay) هم‌زمان با generate_204؛ اولین جواب موفق کافی است
      note.value = 'در حال برقراری اتصال...';
      Future<({bool ok, int ms, String code, String detail})> realCheck() async {
        final done = Completer<({bool ok, int ms, String code, String detail})>();
        var left = 2;
        void fin(({bool ok, int ms, String code, String detail}) r) {
          if (r.ok && !done.isCompleted) done.complete(r);
          if (--left == 0 && !done.isCompleted) done.complete(r);
        }
        unawaited(_android.connectedDelay().then((d) => fin(d > 0
            ? (ok: true, ms: d, code: '', detail: 'core delay ${d}ms')
            : (ok: false, ms: -1, code: 'no_internet', detail: 'core delay failed'))));
        unawaited(Api.tunnelCheck().then(fin));
        return done.future;
      }
      var chk = await realCheck();
      if (!chk.ok && !_cancel) {
        await Future.delayed(const Duration(milliseconds: 300));
        if (!_cancel) chk = await realCheck();
      }
      if (_cancel) return _cancelCode();
      if (!chk.ok) {
        _alog('روش «$pn»: پینگ واقعی ناموفق • ${chk.detail}');
        return chk.code;
      }

      // ۲) آی‌پی: باید عوض شده باشد و (اگر کشور خوانده شد) ایران نباشد
      if (ptOn) {
        final rep = await PersonalTunnel.verify(attempts: 2);
        if (_cancel) return _cancelCode();
        _alog('روش «$pn»: پینگ واقعی ${chk.ms}ms • ${rep.text}');
        final wantIr = '${cfg['code'] ?? ''}'.toUpperCase() == 'IR';
        final inIran = rep.country.toUpperCase() == 'IR' && !wantIr;
        if (rep.known && (!rep.changed || inIran)) {
          _alog('روش «$pn»: داده رد می‌شود ولی آی‌پی از تونل عوض نشده (${rep.exitIp}${rep.country.isEmpty ? '' : ' / ${rep.country}'})');
          return 'no_internet';
        }
      } else {
        _alog('روش «$pn»: پینگ واقعی ${chk.ms}ms');
      }
      if (!_coreUp) return 'core_failed';
      return null;
  }

  Future<bool> _waitOn(Duration max) async {
    final end = DateTime.now().add(max);
    while (DateTime.now().isBefore(end)) {
      if (_cancel) return false;
      if (_coreUp || status.value.phase == Phase.on) return true;
      await Future.delayed(const Duration(milliseconds: 50));
    }
    return false;
  }

  static String get _sbDir => '$_appDir${_sep}singbox';
  static String get _sbExe => Platform.isAndroid ? (AndroidVpn.singboxPath ?? '') : '$_sbDir$_sep${Platform.isWindows ? 'sing-box.exe' : 'sing-box'}';

  Future<int> _sbDelay(String link) async {
    final exe = _sbExe;
    if (exe.isEmpty || !File(exe).existsSync()) return -1;
    var sb = parseSingboxLink(link);
    if (sb == null) return -1;
    final resolved = await _withIp(sb);
    if (resolved != null) {
      sb = resolved;
    } else if (Platform.isAndroid) {
      return -1;
    }
    final epoch = _pingEpoch;
    await _winSem.acquire();
    Process? p;
    File? f;
    try {
      if (epoch != _pingEpoch) return -1;
      final hp = await _freePort();
      final conf = buildSingboxConfig(sb, httpPort: hp, socksPort: hp, template: Cores.templateFor(link), android: Platform.isAndroid);
      if (conf == null) return -1;
      f = File(_tmpFile('nexora_sb_ping_${hp}_${DateTime.now().microsecondsSinceEpoch}.json'));
      await f.writeAsString(jsonEncode(conf));
      p = await Process.start(exe, ['run', '-c', f.path], workingDirectory: Platform.isAndroid ? Directory.systemTemp.path : _sbDir);
      _pingProcs.add(p);
      p.stdout.listen((_) {});
      p.stderr.listen((_) {});
      var up = false;
      for (var i = 0; i < 90; i++) {
        if (epoch != _pingEpoch) return -1;
        try {
          final s = await Socket.connect('127.0.0.1', hp, timeout: const Duration(milliseconds: 150));
          s.destroy();
          up = true;
          break;
        } catch (_) {
          await Future.delayed(const Duration(milliseconds: 40));
        }
      }
      if (!up) return -1;
      return await Api.delayVia('127.0.0.1:$hp');
    } catch (_) {
      return -1;
    } finally {
      if (p != null) _pingProcs.remove(p);
      p?.kill();
      try {
        f?.deleteSync();
      } catch (_) {}
      _winSem.release();
    }
  }

  Future<String?> _attemptSingbox(String link, [int profile = 0]) async {
    final exe = _sbExe;
    if (!File(exe).existsSync()) {
      lastError = 'sing-box در این مسیر پیدا نشد: $exe';
      return 'core_missing';
    }
    final sb0 = parseSingboxLink(link);
    if (sb0 == null) return 'bad_link';
    final sb = (await _withIp(sb0)) ?? sb0;
    final conf = buildSingboxConfig(sb, httpPort: 10809, socksPort: 10808, template: Cores.templateFor(link));
    if (conf == null) return 'bad_link';
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/F', '/IM', 'sing-box.exe']);
      } else {
        await Process.run('pkill', ['-9', '-x', 'sing-box']);
      }
    } catch (_) {}
    final cfgFile = File(_tmpFile('nexora_singbox.json'));
    await cfgFile.writeAsString(jsonEncode(conf));
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['600', cfgFile.path]);
      } catch (_) {}
    }
    _procDead = false;
    final p = await Process.start(exe, ['run', '-c', cfgFile.path], workingDirectory: _sbDir);
    _proc = p;
    final buf = StringBuffer();
    p.stdout.transform(utf8.decoder).listen((s) {
      if (buf.length < 2000) buf.write(s);
    });
    p.stderr.transform(utf8.decoder).listen((s) {
      if (buf.length < 2000) buf.write(s);
    });
    p.exitCode.then((_) {
      _procDead = true;
      if (identical(_proc, p) && !_connecting && status.value.phase != Phase.off) _onProcExit();
    });
    await Future.delayed(const Duration(milliseconds: 1500));
    if (_procDead) {
      lastError = buf.toString();
      return 'core_failed';
    }
    var pm = -1;
    for (var k = 0; k < 3 && !_cancel; k++) {
      pm = await Api.reachMs(proxy: '127.0.0.1:10809', timeout: 6);
      if (pm >= 1 && pm <= 8000) break;
      await Future.delayed(const Duration(milliseconds: 600));
    }
    if (pm < 1 || pm > 8000) return 'no_internet';
    if (profile == 4) {
      final rep = await PersonalTunnel.verify(proxy: '127.0.0.1:10809', attempts: 2);
      _alog('تونل شخصی: ${rep.text}${PersonalTunnel.applied.isEmpty ? '' : ' • ${PersonalTunnel.applied.join(' + ')}'}');
      if (rep.known && !rep.changed) return 'no_internet';
    }
    await _setProxy(true);
    status.value = const VpnStatus(Phase.on);
    _tick?.cancel();
    final sw = Stopwatch()..start();

    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (status.value.phase == Phase.on) status.value = VpnStatus(Phase.on, seconds: sw.elapsedMilliseconds ~/ 1000);
    });
    return null;
  }

  Future<void> _killSb() async {
    final p = _sbProc;
    _sbProc = null;
    if (p != null) {
      try {
        p.kill(ProcessSignal.sigterm);
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 120));
      try {
        p.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
    try {
      _sbCfg?.deleteSync();
    } catch (_) {}
    _sbCfg = null;
  }

  Future<SingboxLink?> _withIp(SingboxLink l) async {
    final h = l.host;
    if (h.isEmpty) return null;
    if (InternetAddress.tryParse(h) != null) return l;
    final c = _ipCache[h];
    if (c != null) return l.withServerIp(c);
    String? ip;
    try {
      final r = await InternetAddress.lookup(h, type: InternetAddressType.IPv4).timeout(const Duration(seconds: 5));
      if (r.isNotEmpty) ip = r.first.address;
    } catch (_) {}
    if (ip == null) {
      for (final u in const ['https://1.1.1.1/dns-query', 'https://8.8.8.8/dns-query']) {
        final id = Random().nextInt(65534) + 1;
        final a = await dohPost(u, dnsQuery(h, 1, id), timeoutMs: 3000);
        if (a != null) ip = _firstA(a);
        if (ip != null) break;
      }
    }
    if (ip == null) return null;
    _ipCache[h] = ip;
    return l.withServerIp(ip);
  }

  String? _firstA(Uint8List a) {
    if (a.length < 12) return null;
    final qd = (a[4] << 8) | a[5];
    final an = (a[6] << 8) | a[7];
    int skip(int o) {
      while (o < a.length) {
        final l = a[o];
        if (l == 0) return o + 1;
        if ((l & 0xC0) == 0xC0) return o + 2;
        o += l + 1;
      }
      return o;
    }

    var i = 12;
    for (var q = 0; q < qd; q++) {
      i = skip(i) + 4;
    }
    for (var k = 0; k < an && i < a.length; k++) {
      i = skip(i);
      if (i + 10 > a.length) return null;
      final t = (a[i] << 8) | a[i + 1];
      final rl = (a[i + 8] << 8) | a[i + 9];
      i += 10;
      if (t == 1 && rl == 4 && i + 4 <= a.length) return '${a[i]}.${a[i + 1]}.${a[i + 2]}.${a[i + 3]}';
      i += rl;
    }
    return null;
  }

  Future<bool> _portUp(int port, {int tries = 60}) async {
    for (var i = 0; i < tries; i++) {
      if (_sbDead || _cancel) return false;
      try {
        final s = await Socket.connect('127.0.0.1', port, timeout: const Duration(milliseconds: 150));
        s.destroy();
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
    }
    return false;
  }

  /// ۱۲ خط آخر خروجی هسته (برای لاگ پنل ادمین)
  String _tailLog(StringBuffer b) {
    final t = b.toString().trim().split('\n').where((e) => e.trim().isNotEmpty).toList();
    if (t.isEmpty) return '';
    final out = t.sublist(max(0, t.length - 12)).join('\n');
    return out.length > 1800 ? out.substring(out.length - 1800) : out;
  }

  String _lastLines(StringBuffer b) {
    final t = b.toString().trim().split('\n').where((e) => e.trim().isNotEmpty).toList();
    if (t.isEmpty) return '';
    return t.sublist(max(0, t.length - 3)).join('\n');
  }

  Future<String?> _attemptSingboxAndroid(Map<String, dynamic> cfg, String link) async {
    final exe = AndroidVpn.singboxPath;
    if (exe == null) {
      lastError = 'libsingbox.so کنار کتابخانه‌های برنامه پیدا نشد (${AndroidVpn.libDiag}). نسخه‌ی کامل (universal یا مخصوص معماری گوشی) را نصب کن؛ نه «شبیه ساز».';
      return 'core_missing';
    }
    final sb0 = parseSingboxLink(link);
    if (sb0 == null) return 'bad_link';
    note.value = 'در حال برقراری اتصال...';
    final sb = (await _withIp(sb0)) ?? sb0;
    if (_cancel) return _cancelCode();
    await _killSb();
    final httpPort = await _freePort();
    final socksPort = await _freePort();
    final conf = buildSingboxConfig(sb, httpPort: httpPort, socksPort: socksPort, template: Cores.templateFor(link), android: true);
    if (conf == null) return 'bad_link';
    final cf = File(_tmpFile('nexora_sb_$socksPort.json'));
    await cf.writeAsString(jsonEncode(conf));
    _sbCfg = cf;
    _sbDead = false;
    final log = StringBuffer();
    note.value = 'در حال برقراری اتصال...';
    Process p;
    try {
      p = await Process.start(exe, ['run', '-c', cf.path], workingDirectory: Directory.systemTemp.path);
    } catch (e) {
      lastError = '$e';
      return 'core_exec';
    }
    _sbProc = p;
    void feed(String s) {
      if (log.length < 4000) log.write(s);
    }

    p.stdout.transform(utf8.decoder).listen(feed, onError: (_) {});
    p.stderr.transform(utf8.decoder).listen(feed, onError: (_) {});
    unawaited(p.exitCode.then((code) {
      if (!identical(_sbProc, p)) return;
      _sbProc = null;
      _sbDead = true;
      if (!_connecting && status.value.phase == Phase.on) {
        note.value = 'هسته‌ی sing-box بسته شد (کد $code)؛ اتصال قطع شد';
        unawaited(_android.stop());
      }
    }));
    if (!await _portUp(socksPort)) {
      if (_cancel) return _cancelCode();
      lastError = _lastLines(log).isEmpty ? 'هسته بدون خروجی بسته شد یا پورت باز نشد' : _lastLines(log);
      return _sbDead ? 'core_failed' : 'core_timeout';
    }

    note.value = 'در حال برقراری اتصال...';
    var ms = -1;
    for (var k = 0; k < 3 && !_cancel && !_sbDead; k++) {
      ms = await Api.reachMs(proxy: '127.0.0.1:$httpPort', timeout: 9);
      if (ms >= 1 && ms <= 9000) break;
    }
    if (_cancel) return _cancelCode();
    if (ms < 1 || ms > 9000) {
      final l = _lastLines(log);
      lastError = l.isEmpty ? 'هسته بالا آمد ولی از سرور جوابی نیامد' : l;
      return _sbDead ? 'core_failed' : 'tunnel_no_internet';
    }

    note.value = 'در حال برقراری اتصال...';
    _coreUp = false;
    bool ok;
    _askingPermission = true;
    try {
      ok = await _android.startChain(cfgTitle(cfg), socksPort);
    } finally {
      await Future.delayed(const Duration(milliseconds: 400));
      _askingPermission = false;
    }
    if (!ok) {
      await _killSb();
      return 'permission';
    }
    _chain = true;
    if (!await _waitOn(const Duration(seconds: 10))) {
      await _killSb();
      return 'timeout';
    }

    var pm = -1;
    for (var k = 0; k < 3 && !_cancel && !_sbDead; k++) {
      pm = await Api.reachMs(proxy: '127.0.0.1:10809', timeout: 6);
      if (pm >= 1 && pm <= 8000) break;
      await Future.delayed(const Duration(milliseconds: 500));
    }
    if (pm < 1 || pm > 8000) {
      lastError = _lastLines(log);
      return 'chain_failed';
    }
    return null;
  }

  Future<String?> _attemptWindows(String link) async {
    var last = 'no_internet';
    for (final profile in <int>[if (Store.stealth && !DirectEngine.isLink(link)) kShield, 3]) {
      if (_cancel) return _cancelCode();
      _alog('روش «${profileName(profile)}»');
      final r = await _attemptDesktopOnce(link, profile);
      if (r == null) return null;
      _alog('روش «${profileName(profile)}» ناموفق [$r]');
      if (r == 'bad_link' || r == 'no_core' || _cancel) return r;
      last = r;
      try {
        _proc?.kill();
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 400));
    }
    return last;
  }

  Future<String?> _attemptDesktopOnce(String link, int profile) async {
    final bp = profile >= 4 ? 3 : profile;
    final conf = buildXrayConfig(
      link,
      httpPort: 10809,
      socksPort: 10808,
      dns: bp == 1 ? _dnsXray() : const <String>[],
      profile: bp,
      upstreamProxy: Store.upstreamProxyEnabled ? Store.upstreamProxy : null,
      tune: bp != 3,
    );
    if (conf == null) return 'bad_link';
    if (profile == kShield) applyShield(conf, ip: PersonalTunnel.serverIp);
    final exe = _xrayExe;
    if (!File(exe).existsSync()) return 'no_core';
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/F', '/IM', 'xray.exe']);
      } else {
        await Process.run('pkill', ['-9', '-x', 'xray']);
      }
    } catch (_) {}
    final cfgFile = File(_tmpFile('nexora_xray.json'));
    await cfgFile.writeAsString(hardenDns(jsonEncode(conf)));
    _procDead = false;
    final p = await Process.start(exe, ['run', '-c', cfgFile.path], workingDirectory: _xrayDir);
    _proc = p;
    final buf = StringBuffer();
    p.stdout.transform(utf8.decoder).listen((s) {
      if (buf.length < 2000) buf.write(s);
    });
    p.stderr.transform(utf8.decoder).listen((s) {
      if (buf.length < 2000) buf.write(s);
    });
    p.exitCode.then((_) {
      _procDead = true;
      if (identical(_proc, p) && !_connecting && status.value.phase != Phase.off) _onProcExit();
    });
    await Future.delayed(const Duration(milliseconds: 1800));
    if (_procDead) {
      lastError = buf.toString();
      return 'core_failed';
    }
    var pm = -1;
    for (var k = 0; k < 3 && !_cancel; k++) {
      pm = await Api.reachMs(proxy: '127.0.0.1:10809');
      if (pm >= 1 && pm <= 8000) break;
      await Future.delayed(const Duration(milliseconds: 700));
    }
    if (pm < 1 || pm > 8000) return 'no_internet';
    await _setProxy(true);
    _lastUp = 0;
    _lastDown = 0;
    var secs = 0;
    status.value = const VpnStatus(Phase.on);
    _tick?.cancel();
    final sw = Stopwatch()..start();
    var lastMs = 0;
    var statsBusy = false;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (statsBusy) return;
      statsBusy = true;
      try {
        final t = await _queryStats(exe);
        final nowMs = sw.elapsedMilliseconds;
        final dt = (nowMs - lastMs) / 1000.0;
        lastMs = nowMs;
        final upS = dt > 0 ? ((t[0] - _lastUp) / dt).round() : 0;
        final downS = dt > 0 ? ((t[1] - _lastDown) / dt).round() : 0;
        _lastUp = t[0];
        _lastDown = t[1];
        secs = nowMs ~/ 1000;
        if (status.value.phase == Phase.on) {
          status.value = VpnStatus(Phase.on, up: t[0], down: t[1], upSpeed: upS < 0 ? 0 : upS, downSpeed: downS < 0 ? 0 : downS, seconds: secs);
        }
      } finally {
        statsBusy = false;
      }
    });
    return null;
  }

  Future<List<int>> _queryStats(String exe) async {
    try {
      final r = await Process.run(exe, ['api', 'statsquery', '--server=127.0.0.1:10085']);
      final m = jsonDecode('${r.stdout}') as Map<String, dynamic>;
      var up = 0;
      var down = 0;
      for (final s in (m['stat'] as List? ?? [])) {
        final n = '${s['name']}';
        final v = int.tryParse('${s['value']}') ?? 0;
        if (n.endsWith('>>>uplink') && n.contains('outbound>>>proxy')) up = v;
        if (n.endsWith('>>>downlink') && n.contains('outbound>>>proxy')) down = v;
      }
      return [up, down];
    } catch (_) {
      return [_lastUp, _lastDown];
    }
  }

  Future<void> _setProxy(bool on) async {

    if (on && !Store.getBool('sysProxy', true)) return;
    // تونل‌سازی جداگانه «فقط انتخاب‌شده‌ها»: پروکسی سیستم روشن نمی‌شود؛ برنامه‌ها با «اجرا با تونل» وصل می‌شوند
    if (on && AppTunnel.mode == TunnelMode.only) return;
    _proxyApplied = on;
    if (Platform.isWindows) {
      const key = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
      await Process.run('reg', ['add', key, '/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', on ? '1' : '0', '/f']);
      if (on) {

        await Process.run('reg', ['add', key, '/v', 'ProxyServer', '/t', 'REG_SZ', '/d', 'http=127.0.0.1:10809;https=127.0.0.1:10809;socks=127.0.0.1:10808', '/f']);
        await Process.run('reg', ['add', key, '/v', 'ProxyOverride', '/t', 'REG_SZ', '/d', 'localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.2*;172.30.*;172.31.*;192.168.*;<local>', '/f']);

        try {
          await Process.run('reg', ['add', r'HKCU\Environment', '/v', 'HTTP_PROXY', '/t', 'REG_SZ', '/d', 'http://127.0.0.1:10809', '/f']);
          await Process.run('reg', ['add', r'HKCU\Environment', '/v', 'HTTPS_PROXY', '/t', 'REG_SZ', '/d', 'http://127.0.0.1:10809', '/f']);
          await Process.run('reg', ['add', r'HKCU\Environment', '/v', 'ALL_PROXY', '/t', 'REG_SZ', '/d', 'socks5://127.0.0.1:10808', '/f']);
        } catch (_) {}
      } else {
        try {
          await Process.run('reg', ['delete', r'HKCU\Environment', '/v', 'HTTP_PROXY', '/f']);
          await Process.run('reg', ['delete', r'HKCU\Environment', '/v', 'HTTPS_PROXY', '/f']);
          await Process.run('reg', ['delete', r'HKCU\Environment', '/v', 'ALL_PROXY', '/f']);
        } catch (_) {}
      }
      await _winRefreshProxy();
    } else if (Platform.isMacOS) {
      await _setProxyMac(on);
    } else if (Platform.isLinux) {
      await _setProxyLinux(on);
    }
  }

  /// ویندوز: بعد از نوشتن رجیستری به WinINET خبر می‌دهیم تا Chrome/Edge/برنامه‌های باز، پروکسی را همان لحظه بخوانند
  /// (بدون این، گاهی تا بسته و باز شدن مرورگر اثر نمی‌کند یا بعد از قطع، پروکسی مرده می‌ماند).
  Future<void> _winRefreshProxy() async {
    try {
      const script = r'''
$sig = '[DllImport("wininet.dll", SetLastError=true)] public static extern bool InternetSetOption(IntPtr h, int o, IntPtr b, int l);'
$t = Add-Type -MemberDefinition $sig -Name NxWinInet -Namespace Nexora -PassThru
[void]$t::InternetSetOption([IntPtr]::Zero, 39, [IntPtr]::Zero, 0)
[void]$t::InternetSetOption([IntPtr]::Zero, 37, [IntPtr]::Zero, 0)
''';
      final bytes = <int>[];
      for (final u in script.codeUnits) {
        bytes.add(u & 0xff);
        bytes.add((u >> 8) & 0xff);
      }
      await Process.run('powershell', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', base64Encode(bytes)])
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }

  Future<void> _run(String exe, List<String> args) async {
    try {
      await Process.run(exe, args);
    } catch (_) {

    }
  }

  Future<void> _setProxyMac(bool on) async {
    try {
      final r = await Process.run('networksetup', ['-listallnetworkservices']);
      final services = '${r.stdout}'
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty && !e.startsWith('*') && !e.startsWith('An asterisk'))
          .toList();
      for (final svc in services) {
        if (on) {
          await _run('networksetup', ['-setwebproxy', svc, '127.0.0.1', '10809']);
          await _run('networksetup', ['-setsecurewebproxy', svc, '127.0.0.1', '10809']);
          await _run('networksetup', ['-setsocksfirewallproxy', svc, '127.0.0.1', '10808']);
          await _run('networksetup', ['-setproxybypassdomains', svc, 'localhost', '127.0.0.1', '*.local', '169.254/16', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16']);
        }
        final st = on ? 'on' : 'off';
        await _run('networksetup', ['-setwebproxystate', svc, st]);
        await _run('networksetup', ['-setsecurewebproxystate', svc, st]);
        await _run('networksetup', ['-setsocksfirewallproxystate', svc, st]);
      }
    } catch (_) {}
  }

  Future<void> _setProxyLinux(bool on) async {
    const g = 'org.gnome.system.proxy';
    if (on) {
      for (final proto in ['http', 'https']) {
        await _run('gsettings', ['set', '$g.$proto', 'host', '127.0.0.1']);
        await _run('gsettings', ['set', '$g.$proto', 'port', '10809']);
      }
      await _run('gsettings', ['set', '$g.socks', 'host', '127.0.0.1']);
      await _run('gsettings', ['set', '$g.socks', 'port', '10808']);
    }
    if (on) {
      await _run('gsettings', ['set', g, 'ignore-hosts', "['localhost', '127.0.0.0/8', '::1', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '*.local']"]);
    }
    await _run('gsettings', ['set', g, 'mode', on ? 'manual' : 'none']);
    for (final kw in ['kwriteconfig6', 'kwriteconfig5']) {
      const grp = 'Proxy Settings';
      await _run(kw, ['--file', 'kioslaverc', '--group', grp, '--key', 'ProxyType', on ? '1' : '0']);
      if (on) {
        await _run(kw, ['--file', 'kioslaverc', '--group', grp, '--key', 'httpProxy', 'http://127.0.0.1 10809']);
        await _run(kw, ['--file', 'kioslaverc', '--group', grp, '--key', 'httpsProxy', 'http://127.0.0.1 10809']);
        await _run(kw, ['--file', 'kioslaverc', '--group', grp, '--key', 'socksProxy', 'socks5://127.0.0.1 10808']);
        await _run(kw, ['--file', 'kioslaverc', '--group', grp, '--key', 'NoProxyFor', 'localhost,127.0.0.1,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16']);
      }
    }
    // KDE: برنامه‌های باز باید از تغییر تنظیم پروکسی باخبر شوند
    await _run('dbus-send', ['--session', '--type=signal', '/KIO/Scheduler', 'org.kde.KIO.Scheduler.reparseSlaveConfiguration', 'string:']);
  }

  Future<void> _stopWindowsState() async {
    _proc = null;
    await _setProxy(false);
    if (Platform.isWindows && Store.autoTimezoneSync) {
      unawaited(Api.restoreWindowsTimezone());
    }
    _afterDisconnected();
  }

  Future<void> _stopCore() async {
    _chain = false;
    _tick?.cancel();
    if (Platform.isAndroid) {
      await _android.stop();
      await _killSb();
      await Future.delayed(const Duration(milliseconds: 400));
      if (_connecting) status.value = const VpnStatus(Phase.connecting);
    } else if (_desktop) {
      final p = _proc;
      _proc = null;
      p?.kill();
      await _setProxy(false);
      if (Platform.isWindows && Store.autoTimezoneSync) {
        unawaited(Api.restoreWindowsTimezone());
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
  }

  /// واقعاً وصل است؟ (تونل بالا آمده و یا آی‌پی/پینگ واقعی از مسیر آن خوانده شده)
  bool get verified => geo.value != null || connectedMs.value > 0;
  Listenable get verifyListenable => Listenable.merge([status, health, geo, connectedMs]);

  /// الان وسط مراحل اتصال هستیم؟ (هنوز تثبیت/تست پینگ تمام نشده)
  bool get isConnecting => _connecting;

  /// قطع کردن در هر وضعیتی: چه وصل باشد، چه وسط ساخت تونل/برقراری اتصال/تست پینگ.
  /// تا کامل آزاد شدن مراحل اتصال صبر می‌کند تا اتصال بعدی (مثلاً تغییر سرور) «busy» نگیرد.
  Future<void> hardDisconnect() async {
    _cancel = true;
    await disconnect();
    for (var i = 0; i < 120 && _connecting; i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    // بعد از قطع هیچ تست/پینگی نباید ادامه پیدا کند
    _healthT?.cancel();
    _msEpoch++;
    health.value = 0;
    connectedMs.value = 0;
    if (!_connecting && status.value.phase != Phase.off) status.value = VpnStatus.idle;
  }

  Future<void> disconnect() async {
    _cancel = true;
    _stopRequested = true;
    if (SimEnv.active) {
      _afterDisconnected();
      return;
    }
    if (Platform.isAndroid) {
      await _android.stop();
      await _killSb();
      _afterDisconnected();
    } else if (_desktop) {
      final p = _proc;
      _proc = null;
      p?.kill();
      await _setProxy(false);
      if (Platform.isWindows && Store.autoTimezoneSync) {
        unawaited(Api.restoreWindowsTimezone());
      }
      _afterDisconnected();
    } else {
      status.value = VpnStatus.idle;
    }
  }
}

String connReasonFa(String code) {
  switch (code) {
    case 'no_internet':
      return 'تونل وصل شد ولی اینترنت واقعی عبور نکرد';
    case 'no_data':
      return 'تونل وصل شد و درخواست کوچک جواب داد ولی دانلود/آپلود واقعی عبور نکرد (MTU یا قطع داده)';
    case 'timeout':
      return 'هسته در ۱۰ ثانیه بالا نیامد';
    case 'core_failed':
      return 'هسته بالا آمد و بلافاصله بسته شد (کانفیگ/لینک مشکل دارد)';
    case 'core_timeout':
      return 'هسته اجرا شد ولی پورت محلی آماده نشد';
    case 'core_exec':
      return 'اجرای هسته روی این دستگاه ممکن نشد';
    case 'core_missing':
      return 'هسته‌ی این پروتکل در نسخه‌ی برنامه نیست';
    case 'no_core':
      return 'فایل هسته‌ی اتصال پیدا نشد';
    case 'tunnel_no_internet':
      return 'هسته sing-box بالا آمد ولی سرور جواب نداد (پورت/رمز/UDP یا فیلترینگ)';
    case 'chain_failed':
      return 'VPN بالا آمد ولی مسیر تا هسته جواب نداد';
    case 'server_dns':
      return 'آدرس (دامنه) سرور resolve نشد';
    case 'permission':
      return 'کاربر دسترسی VPN را نداد';
    case 'bad_link':
      return 'لینک کانفیگ معتبر نیست';
    case 'core_disabled':
      return 'هسته توسط ادمین غیرفعال است';
    case 'no_valid_ping':
      return 'هیچ کانفیگی پینگ معتبر نداشت';
    case 'no_config':
      return 'کانفیگی دریافت نشده بود';
    case 'awg_unsupported':
      return 'AmneziaWG در این پلتفرم پشتیبانی نمی‌شود';
    default:
      return 'خطای نامشخص';
  }
}
