import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'notices.dart';
import 'updater.dart';

const Color _bg0 = Color(0xFF050A1A);
const Color _bg1 = Color(0xFF0B1534);
const Color _blue = Color(0xFF1F6BFF);
const Color _sky = Color(0xFF38C8FF);
const Color _ice = Color(0xFFB9CCF5);
const Color _dim = Color(0xFF8FA3C4);
const Color _green = Color(0xFF2BF0A5);
const Color _amber = Color(0xFFFFC043);
const Color _red = Color(0xFFFF5470);

TextStyle _t(double size, {Color color = Colors.white, FontWeight w = FontWeight.w600, double h = 1.5}) =>
    TextStyle(fontFamily: 'Vazirmatn', fontSize: size, color: color, fontWeight: w, height: h);

Future<void> _open(String url) async {
  try {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {}
}

// ====================================================================== زنگ با نشان عدد

/// آیکن زنگ با نقطه‌ی قرمز و عدد؛ در هدر خانه استفاده می‌شود
class NoticeBell extends StatelessWidget {
  const NoticeBell({super.key, required this.onTap, this.color = const Color(0xFF6FA2FF), this.size = 28});
  final VoidCallback onTap;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Notices.listenable,
      builder: (context, _) {
        final n = Notices.badge;
        return InkResponse(
          onTap: onTap,
          radius: 24,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Stack(clipBehavior: Clip.none, children: [
              Icon(n > 0 ? Icons.notifications_active_rounded : Icons.notifications_none_rounded, color: n > 0 ? Colors.white : color, size: size),
              if (n > 0)
                Positioned(
                  right: -5,
                  top: -5,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _red,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: _bg0, width: 1.6),
                      boxShadow: const [BoxShadow(color: Color(0x88FF5470), blurRadius: 8)],
                    ),
                    child: Text(n > 9 ? '+۹' : faDigits(n), style: _t(10, w: FontWeight.w800, h: 1.1)),
                  ),
                ),
            ]),
          ),
        );
      },
    );
  }
}

/// نشان کوچک برای تایل «اعلان‌ها» در تنظیمات
class NoticeBadgeText extends StatelessWidget {
  const NoticeBadgeText({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Notices.listenable,
        builder: (context, _) {
          final n = Notices.badge;
          if (n == 0) return const SizedBox.shrink();
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(color: _red, borderRadius: BorderRadius.circular(20)),
            child: Text(faDigits(n), style: _t(11, w: FontWeight.w800, h: 1.3)),
          );
        },
      );
}

// ====================================================================== صفحه‌ی اعلان‌ها

class NoticesPage extends StatefulWidget {
  const NoticesPage({super.key});

  @override
  State<NoticesPage> createState() => _NoticesPageState();
}

class _NoticesPageState extends State<NoticesPage> {
  late final Set<int> _newAtOpen;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    Notices.init();
    _newAtOpen = {for (final e in Notices.items) if (!Notices.isRead(e.id)) e.id};
    Notices.rev.addListener(_onRev);
    _load();
  }

  void _onRev() {
    if (!mounted) return;
    for (final e in Notices.items) {
      if (!Notices.isRead(e.id)) _newAtOpen.add(e.id);
    }
    setState(() {});
  }

  Future<void> _load() async {
    await Notices.refresh(checkUpdate: DateTime.now().difference(Updater.checkedAt) > const Duration(minutes: 2));
    if (!mounted) return;
    setState(() => _loading = false);
    // چند لحظه بعد از دیدن، همه «خوانده» حساب می‌شوند
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    if (mounted) await Notices.markAllRead();
  }

  @override
  void dispose() {
    Notices.rev.removeListener(_onRev);
    unawaited(Notices.markAllRead());
    super.dispose();
  }

  Future<void> _refresh() async {
    await Notices.refresh(checkUpdate: true);
    // نتیجه‌ی بررسی آپدیت کمی بعد می‌رسد
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final items = Notices.items;
    return Scaffold(
      backgroundColor: _bg0,
      appBar: AppBar(
        backgroundColor: _bg0,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text('اعلان‌ها', style: _t(19, w: FontWeight.w800)),
        actions: [
          IconButton(tooltip: 'بررسی دوباره', onPressed: _refresh, icon: const Icon(Icons.refresh_rounded, color: _sky)),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_bg0, Color(0xFF07112B)]),
        ),
        child: RefreshIndicator(
          onRefresh: _refresh,
          color: _sky,
          backgroundColor: _bg1,
          child: ValueListenableBuilder<ReleaseInfo?>(
            valueListenable: Updater.available,
            builder: (context, rel, _) {
              final children = <Widget>[
                if (rel != null && Updater.supported) UpdateDownloadCard(key: ValueKey('upd_${rel.version}'), release: rel),
                for (final n in items) NoticeCard(key: ValueKey('n_${n.id}'), notice: n, fresh: _newAtOpen.contains(n.id)),
              ];
              if (children.isEmpty) {
                return ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
                  SizedBox(height: MediaQuery.of(context).size.height * 0.2),
                  Icon(Icons.notifications_off_outlined, size: 64, color: _dim.withOpacity(0.55)),
                  const SizedBox(height: 14),
                  Center(child: Text(_loading ? 'در حال دریافت…' : 'اعلان جدیدی وجود ندارد', style: _t(15, color: _dim))),
                  if (!_loading && Updater.supported) ...[
                    const SizedBox(height: 6),
                    Center(child: Text('برنامه‌ی تو به‌روز است', style: _t(12.5, color: _dim.withOpacity(0.8)))),
                  ],
                ]);
              }
              return ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
                itemCount: children.length,
                separatorBuilder: (_, __) => const SizedBox(height: 14),
                itemBuilder: (_, i) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: children[i])),
              );
            },
          ),
        ),
      ),
    );
  }
}

// ====================================================================== کارت دانلود آپدیت

enum _Ph { idle, downloading, done, error }

class UpdateDownloadCard extends StatefulWidget {
  const UpdateDownloadCard({super.key, required this.release});
  final ReleaseInfo release;

  @override
  State<UpdateDownloadCard> createState() => _UpdateDownloadCardState();
}

class _UpdateDownloadCardState extends State<UpdateDownloadCard> with SingleTickerProviderStateMixin {
  late final AnimationController _fx = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  Timer? _poll;
  _Ph _ph = _Ph.idle;
  AppInfo? _info;
  ReleaseAsset? _asset;
  UpdateStatus? _st;
  String _hint = '', _err = '';
  bool _notesOpen = false, _autoInstalled = false;

  // سرعت و زمان باقی‌مانده
  int _lastBytes = 0;
  DateTime _lastAt = DateTime.now();
  double _speed = 0; // بایت بر ثانیه (میانگین نمایی)

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      _info = await Updater.appInfo();
      _asset = widget.release.assetFor(_info!.abi);
      final st = await Updater.status();
      if (!mounted) return;
      if (st.state == 'downloading') {
        _beginPolling();
      } else if (st.state == 'done' && st.version == widget.release.version) {
        setState(() {
          _st = st;
          _ph = _Ph.done;
        });
      } else if (st.state == 'error') {
        setState(() {
          _st = st;
          _ph = _Ph.error;
          _err = _friendly(st.error);
        });
      } else {
        setState(() {});
      }
    } catch (_) {
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _fx.dispose();
    super.dispose();
  }

  String _friendly(String e) {
    final s = e.toLowerCase();
    if (s.contains('space') || s.contains('enospc')) return 'فضای گوشی کافی نیست.';
    if (s.contains('socket') || s.contains('network') || s.contains('timeout') || s.contains('host')) return 'اینترنت قطع شد یا سرور در دسترس نیست.';
    if (s.contains('http')) return 'سرور فایل را نداد ($e)';
    return e.isEmpty ? 'دانلود ناموفق بود.' : e;
  }

  Future<void> _start() async {
    final a = _asset;
    if (a == null) return;
    setState(() {
      _ph = _Ph.downloading;
      _err = '';
      _hint = '';
      _speed = 0;
      _lastBytes = 0;
      _lastAt = DateTime.now();
      _autoInstalled = false;
      _st = UpdateStatus('downloading', 0, a.size, widget.release.version, '');
    });
    try {
      await Updater.start(widget.release, a);
      _beginPolling();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ph = _Ph.error;
        _err = _friendly('$e');
      });
    }
  }

  void _beginPolling() {
    _poll?.cancel();
    if (mounted) setState(() => _ph = _Ph.downloading);
    _lastBytes = _st?.received ?? 0;
    _lastAt = DateTime.now();
    _poll = Timer.periodic(const Duration(milliseconds: 350), (_) => _tick());
  }

  Future<void> _tick() async {
    try {
      final st = await Updater.status();
      if (!mounted) return;
      final now = DateTime.now();
      final dt = now.difference(_lastAt).inMilliseconds / 1000.0;
      if (dt > 0.25 && st.received >= _lastBytes) {
        final inst = (st.received - _lastBytes) / dt;
        _speed = _speed == 0 ? inst : _speed * 0.7 + inst * 0.3;
        _lastBytes = st.received;
        _lastAt = now;
      }
      if (st.state == 'done') {
        _poll?.cancel();
        setState(() {
          _st = st;
          _ph = _Ph.done;
        });
        if (!_autoInstalled) {
          _autoInstalled = true;
          await _install();
        }
      } else if (st.state == 'error') {
        _poll?.cancel();
        setState(() {
          _st = st;
          _ph = _Ph.error;
          _err = _friendly(st.error);
        });
      } else if (st.state == 'idle') {
        _poll?.cancel();
        setState(() => _ph = _Ph.idle); // لغو شد
      } else {
        setState(() => _st = st);
      }
    } catch (_) {}
  }

  Future<void> _cancel() async {
    try {
      await Updater.cancel();
    } catch (_) {}
    _poll?.cancel();
    if (mounted) setState(() => _ph = _Ph.idle);
  }

  Future<void> _install() async {
    try {
      final r = await Updater.install();
      if (!mounted) return;
      setState(() {
        _hint = r == 'need_permission'
            ? 'اجازه‌ی «نصب از این منبع» را روشن کن، برگرد و دوباره «نصب» را بزن.'
            : r == 'no_file'
                ? 'فایل آپدیت پیدا نشد؛ دوباره دانلود کن.'
                : (Platform.isAndroid ? 'نصب‌کننده‌ی اندروید باز شد؛ نصب را تأیید کن. اطلاعات و لاگین‌هایت حفظ می‌شود.' : 'نصب‌کننده اجرا شد؛ برنامه بعد از نصب دوباره باز می‌شود.');
      });
      if (r == 'no_file') {
        await Updater.clear();
        if (mounted) setState(() => _ph = _Ph.idle);
      }
    } catch (e) {
      if (mounted) setState(() => _hint = _friendly('$e'));
    }
  }

  // ---------------------------------------------------------------- ساخت UI

  String _eta() {
    final st = _st;
    if (st == null || st.total <= 0 || _speed < 2048) return '';
    final sec = ((st.total - st.received) / _speed).ceil();
    if (sec <= 1) return 'چند لحظه‌ی دیگر';
    if (sec < 60) return '${faDigits(sec)} ثانیه مانده';
    return '${faDigits(sec ~/ 60)} دقیقه و ${faDigits(sec % 60)} ثانیه مانده';
  }

  String _speedText() {
    if (_speed < 2048) return '…';
    if (_speed >= 1048576) return '${faDigits((_speed / 1048576).toStringAsFixed(1))} مگابایت بر ثانیه';
    return '${faDigits((_speed / 1024).round())} کیلوبایت بر ثانیه';
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release;
    final size = _asset?.size ?? 0;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF1A47C8), Color(0xFF0B1B5C), Color(0xFF071030)]),
        boxShadow: const [BoxShadow(color: Color(0x551F6BFF), blurRadius: 28, offset: Offset(0, 10))],
      ),
      padding: const EdgeInsets.all(1.6),
      child: Container(
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(25), color: const Color(0xFF081233)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: Stack(children: [
            // درخشش پس‌زمینه
            Positioned(
              top: -60,
              left: -40,
              child: Container(
                width: 190,
                height: 190,
                decoration: const BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: [Color(0x441F6BFF), Color(0x001F6BFF)])),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  _Rocket(fx: _fx, busy: _ph == _Ph.downloading, done: _ph == _Ph.done),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('نسخه‌ی جدید NEXORA آماده است', style: _t(16, w: FontWeight.w800)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        _chip('v${faDigits(r.version)}', _sky, ltr: true),
                        if (_info != null) _chip('فعلی ${faDigits(_info!.versionName)}', _dim, ltr: false),
                        if (size > 0) _chip(humanSize(size), _amber),
                      ]),
                    ]),
                  ),
                ]),
                if (r.notes.trim().isNotEmpty) ...[
                  const SizedBox(height: 14),
                  GestureDetector(
                    onTap: () => setState(() => _notesOpen = !_notesOpen),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x1FFFFFFF))),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          const Icon(Icons.auto_awesome_rounded, size: 15, color: _amber),
                          const SizedBox(width: 6),
                          Text('چه چیزی جدیده؟', style: _t(12.5, color: _amber, w: FontWeight.w800)),
                          const Spacer(),
                          Icon(_notesOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: _dim),
                        ]),
                        const SizedBox(height: 6),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          alignment: Alignment.topCenter,
                          child: Text(r.notes.trim(), maxLines: _notesOpen ? 40 : 3, overflow: TextOverflow.ellipsis, style: _t(12.5, color: _ice, w: FontWeight.w500, h: 1.75)),
                        ),
                      ]),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: KeyedSubtree(key: ValueKey(_ph), child: _body())),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _chip(String s, Color c, {bool ltr = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(color: c.withOpacity(0.14), borderRadius: BorderRadius.circular(30), border: Border.all(color: c.withOpacity(0.45))),
        child: Text(s, textDirection: ltr ? TextDirection.ltr : null, style: _t(11, color: c, w: FontWeight.w700, h: 1.3)),
      );

  Widget _body() {
    switch (_ph) {
      case _Ph.idle:
        if (_asset == null) {
          return Text('فایل مناسب این دستگاه پیدا نشد.', textAlign: TextAlign.center, style: _t(13, color: _dim));
        }
        return _BigButton(icon: Icons.download_rounded, label: 'دانلود و نصب آپدیت', onTap: _start);
      case _Ph.downloading:
        final st = _st;
        final total = st?.total ?? 0;
        final got = st?.received ?? 0;
        final pct = st?.percent ?? 0;
        final known = total > 0;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(known ? faDigits(pct) : '…', style: _t(40, w: FontWeight.w900, h: 1)),
            Padding(padding: const EdgeInsets.only(bottom: 6, right: 4, left: 4), child: Text(known ? '٪' : '', style: _t(18, color: _sky, w: FontWeight.w800, h: 1))),
            const Spacer(),
            Text('در حال دانلود', style: _t(13, color: _sky, w: FontWeight.w800)),
          ]),
          const SizedBox(height: 12),
          _GlowBar(fx: _fx, value: known ? (got / total).clamp(0.0, 1.0) : null),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: _stat(Icons.cloud_download_outlined, known ? '${faDigits((got / 1048576).toStringAsFixed(1))} از ${faDigits((total / 1048576).toStringAsFixed(1))} مگابایت' : '${faDigits((got / 1048576).toStringAsFixed(1))} مگابایت')),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: _stat(Icons.speed_rounded, _speedText())),
            Expanded(child: _stat(Icons.timer_outlined, _eta().isEmpty ? '…' : _eta())),
          ]),
          const SizedBox(height: 6),
          Text('می‌توانی از برنامه خارج شوی؛ دانلود در پس‌زمینه ادامه دارد و پیشرفتش در نوتیفیکیشن گوشی دیده می‌شود.', style: _t(11.5, color: _dim, w: FontWeight.w500, h: 1.7)),
          const SizedBox(height: 10),
          _SoftButton(label: 'لغو دانلود', onTap: _cancel),
        ]);
      case _Ph.done:
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.check_circle_rounded, color: _green, size: 22),
            const SizedBox(width: 8),
            Text('دانلود کامل شد', style: _t(15, color: _green, w: FontWeight.w800)),
          ]),
          const SizedBox(height: 10),
          const _GlowBar(fx: null, value: 1, color: _green),
          const SizedBox(height: 14),
          _BigButton(icon: Icons.system_update_alt_rounded, label: 'نصب آپدیت', onTap: _install, green: true),
          if (_hint.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_hint, textAlign: TextAlign.center, style: _t(12, color: _ice, w: FontWeight.w500, h: 1.7))),
        ]);
      case _Ph.error:
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.error_outline_rounded, color: _red, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(_err.isEmpty ? 'دانلود ناموفق بود.' : _err, style: _t(12.5, color: const Color(0xFFFFB3C0), w: FontWeight.w600, h: 1.6))),
          ]),
          const SizedBox(height: 12),
          _BigButton(icon: Icons.refresh_rounded, label: 'تلاش دوباره', onTap: () async {
            await Updater.clear().catchError((_) {});
            await _start();
          }),
        ]);
    }
  }

  Widget _stat(IconData ic, String s) => Row(children: [
        Icon(ic, size: 16, color: _sky),
        const SizedBox(width: 6),
        Flexible(child: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: _t(12, color: _ice, w: FontWeight.w600, h: 1.3))),
      ]);
}

/// موشک/آیکن آپدیت با هاله‌ی چرخان
class _Rocket extends StatelessWidget {
  const _Rocket({required this.fx, required this.busy, required this.done});
  final AnimationController fx;
  final bool busy, done;

  @override
  Widget build(BuildContext context) {
    final c = done ? _green : _sky;
    return AnimatedBuilder(
      animation: fx,
      builder: (context, _) {
        final bob = busy ? math.sin(fx.value * 2 * math.pi) * 3 : 0.0;
        return SizedBox(
          width: 58,
          height: 58,
          child: Stack(alignment: Alignment.center, children: [
            Transform.rotate(
              angle: fx.value * 2 * math.pi,
              child: Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(shape: BoxShape.circle, gradient: SweepGradient(colors: [c.withOpacity(0), c, c.withOpacity(0)])),
              ),
            ),
            Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF0B1B4D)),
            ),
            Transform.translate(offset: Offset(0, bob), child: Icon(done ? Icons.check_rounded : Icons.rocket_launch_rounded, color: c, size: 27)),
          ]),
        );
      },
    );
  }
}

/// نوار پیشرفت درخشان؛ value = null یعنی نامعلوم (حرکت دائمی)
class _GlowBar extends StatelessWidget {
  const _GlowBar({required this.fx, required this.value, this.color = _sky});
  final AnimationController? fx;
  final double? value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final bar = SizedBox(height: 16, child: LayoutBuilder(builder: (context, cs) {
      return CustomPaint(size: Size(cs.maxWidth, 16), painter: _BarPainter(t: fx?.value ?? 0.5, v: value, color: color));
    }));
    if (fx == null) return bar;
    return AnimatedBuilder(animation: fx!, builder: (_, __) => SizedBox(height: 16, child: LayoutBuilder(builder: (context, cs) => CustomPaint(size: Size(cs.maxWidth, 16), painter: _BarPainter(t: fx!.value, v: value, color: color)))));
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({required this.t, required this.v, required this.color});
  final double t;
  final double? v;
  final Color color;

  @override
  void paint(Canvas canvas, Size s) {
    final r = Radius.circular(s.height / 2);
    final track = RRect.fromRectAndRadius(Offset.zero & s, r);
    canvas.drawRRect(track, Paint()..color = const Color(0x22FFFFFF));
    canvas.drawRRect(track, Paint()..style = PaintingStyle.stroke..strokeWidth = 1..color = const Color(0x22FFFFFF));

    double a, b;
    if (v == null) {
      final w = s.width * 0.32;
      a = (s.width + w) * t - w;
      b = a + w;
      a = a.clamp(0.0, s.width);
      b = b.clamp(0.0, s.width);
    } else {
      a = 0;
      b = (s.width * v!).clamp(0.0, s.width);
    }
    if (b - a < 1) return;
    final fill = RRect.fromRectAndRadius(Rect.fromLTRB(a, 0, b, s.height), r);
    // درخشش زیر نوار
    canvas.drawRRect(fill, Paint()..color = color.withOpacity(0.45)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    canvas.save();
    canvas.clipRRect(fill);
    canvas.drawRect(
      fill.outerRect,
      Paint()..shader = LinearGradient(colors: [_blue, color]).createShader(fill.outerRect),
    );
    // خط‌های مورب متحرک
    final stripe = Paint()..color = const Color(0x2BFFFFFF)..strokeWidth = 7;
    final step = 22.0;
    final off = (t * step * 2) % (step * 2);
    for (double x = a - s.height * 2 + off; x < b + s.height; x += step) {
      canvas.drawLine(Offset(x, s.height + 2), Offset(x + s.height, -2), stripe);
    }
    // برق بالای نوار
    canvas.drawRect(Rect.fromLTRB(a, 0, b, s.height * 0.45), Paint()..color = const Color(0x22FFFFFF));
    canvas.restore();
    // نقطه‌ی درخشان سر نوار
    if (v != null && v! < 1) {
      canvas.drawCircle(Offset(b, s.height / 2), 6, Paint()..color = Colors.white..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4));
    }
  }

  @override
  bool shouldRepaint(covariant _BarPainter o) => o.t != t || o.v != v || o.color != color;
}

class _BigButton extends StatelessWidget {
  const _BigButton({required this.icon, required this.label, required this.onTap, this.green = false});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool green;

  @override
  Widget build(BuildContext context) {
    final cols = green ? const [Color(0xFF14C98A), Color(0xFF0E9F73)] : const [Color(0xFF2F7BFF), Color(0xFF1546D8)];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          height: 54,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            gradient: LinearGradient(colors: cols),
            boxShadow: [BoxShadow(color: cols.first.withOpacity(0.5), blurRadius: 18, offset: const Offset(0, 6))],
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, color: Colors.white, size: 24),
            const SizedBox(width: 10),
            Text(label, style: _t(16, w: FontWeight.w800, h: 1.2)),
          ]),
        ),
      ),
    );
  }
}

class _SoftButton extends StatelessWidget {
  const _SoftButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(foregroundColor: _dim, minimumSize: const Size.fromHeight(42), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: Color(0x33FFFFFF)))),
        child: Text(label, style: _t(13, color: _dim, w: FontWeight.w700, h: 1.2)),
      );
}

// ====================================================================== کارت اعلان

({IconData icon, Color color, String label}) _kindStyle(String kind) {
  switch (kind) {
    case 'warning':
      return (icon: Icons.warning_amber_rounded, color: _amber, label: 'هشدار');
    case 'update':
      return (icon: Icons.system_update_alt_rounded, color: _sky, label: 'آپدیت');
    case 'success':
      return (icon: Icons.check_circle_outline_rounded, color: _green, label: 'خبر خوب');
    default:
      return (icon: Icons.campaign_rounded, color: const Color(0xFF6FA2FF), label: 'اطلاعیه');
  }
}

String _ago(DateTime? d) {
  if (d == null) return '';
  final diff = DateTime.now().difference(d);
  if (diff.inMinutes < 1) return 'همین الان';
  if (diff.inMinutes < 60) return '${faDigits(diff.inMinutes)} دقیقه پیش';
  if (diff.inHours < 24) return '${faDigits(diff.inHours)} ساعت پیش';
  if (diff.inDays < 30) return '${faDigits(diff.inDays)} روز پیش';
  return '${faDigits(d.year)}/${faDigits(d.month.toString().padLeft(2, '0'))}/${faDigits(d.day.toString().padLeft(2, '0'))}';
}

IconData _fileIcon(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.apk')) return Icons.android_rounded;
  if (RegExp(r'\.(zip|rar|7z|gz|tar)$').hasMatch(n)) return Icons.folder_zip_rounded;
  if (n.endsWith('.pdf')) return Icons.picture_as_pdf_rounded;
  if (RegExp(r'\.(png|jpe?g|gif|webp)$').hasMatch(n)) return Icons.image_rounded;
  if (RegExp(r'\.(mp4|mkv|mov|webm)$').hasMatch(n)) return Icons.movie_rounded;
  if (RegExp(r'\.(mp3|wav|ogg|m4a)$').hasMatch(n)) return Icons.audiotrack_rounded;
  if (RegExp(r'\.(exe|msi|dmg|pkg|deb|rpm)$').hasMatch(n)) return Icons.install_desktop_rounded;
  return Icons.insert_drive_file_rounded;
}

class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.notice, this.fresh = false, this.inDialog = false});
  final Notice notice;
  final bool fresh;
  final bool inDialog;

  @override
  Widget build(BuildContext context) {
    final n = notice;
    final k = _kindStyle(n.kind);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [k.color.withOpacity(fresh ? 0.55 : 0.28), const Color(0x11FFFFFF)]),
        boxShadow: fresh ? [BoxShadow(color: k.color.withOpacity(0.25), blurRadius: 18)] : null,
      ),
      padding: const EdgeInsets.all(1.2),
      child: Container(
        decoration: BoxDecoration(color: _bg1, borderRadius: BorderRadius.circular(21)),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (n.hasImage) NoticeImage(url: n.imageUrl),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(color: k.color.withOpacity(0.15), borderRadius: BorderRadius.circular(30)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(k.icon, size: 14, color: k.color),
                    const SizedBox(width: 5),
                    Text(k.label, style: _t(11, color: k.color, w: FontWeight.w800, h: 1.3)),
                  ]),
                ),
                if (n.pinned) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.push_pin_rounded, size: 15, color: _amber),
                ],
                if (fresh) ...[
                  const SizedBox(width: 8),
                  Container(width: 8, height: 8, decoration: const BoxDecoration(color: _red, shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x99FF5470), blurRadius: 6)])),
                ],
                const Spacer(),
                Text(_ago(n.at), style: _t(11, color: _dim, w: FontWeight.w500, h: 1.3)),
              ]),
              if (n.title.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(n.title, style: _t(16.5, w: FontWeight.w800, h: 1.5)),
              ],
              if (n.body.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(n.body, style: _t(13.5, color: _ice, w: FontWeight.w500, h: 1.85)),
              ],
              if (n.hasFile) ...[
                const SizedBox(height: 14),
                _FileTile(notice: n),
              ],
              if (n.hasButton) ...[
                const SizedBox(height: 14),
                _BigButton(icon: Icons.open_in_new_rounded, label: n.buttonLabel.isEmpty ? 'باز کردن' : n.buttonLabel, onTap: () => _open(n.buttonUrl)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile({required this.notice});
  final Notice notice;

  @override
  Widget build(BuildContext context) {
    final n = notice;
    final name = n.fileName.isEmpty ? Uri.tryParse(n.fileUrl)?.pathSegments.lastOrNull ?? 'فایل' : n.fileName;
    return InkWell(
      onTap: () => _open(n.fileUrl),
      borderRadius: BorderRadius.circular(16),
      child: Ink(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0x14FFFFFF), borderRadius: BorderRadius.circular(16), border: Border.all(color: const Color(0x26FFFFFF))),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: _blue.withOpacity(0.22), borderRadius: BorderRadius.circular(13)),
            child: Icon(_fileIcon(name), color: _sky, size: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr, style: _t(13, w: FontWeight.w700, h: 1.3)),
              if (n.fileSize > 0) Padding(padding: const EdgeInsets.only(top: 3), child: Text(humanSize(n.fileSize), style: _t(11.5, color: _dim, w: FontWeight.w500, h: 1.3))),
            ]),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF2F7BFF), Color(0xFF1546D8)]), borderRadius: BorderRadius.circular(12)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.download_rounded, size: 17, color: Colors.white),
              const SizedBox(width: 5),
              Text('دانلود', style: _t(12, w: FontWeight.w800, h: 1.2)),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// عکس اعلان: با همان روش‌های اتصال برنامه (مستقیم/DNS شخصی/پراکسی) گرفته می‌شود؛ لمس = نمایش تمام‌صفحه
class NoticeImage extends StatefulWidget {
  const NoticeImage({super.key, required this.url});
  final String url;

  @override
  State<NoticeImage> createState() => _NoticeImageState();
}

class _NoticeImageState extends State<NoticeImage> {
  late Future<Uint8List?> _f = Notices.image(widget.url);

  @override
  void didUpdateWidget(covariant NoticeImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _f = Notices.image(widget.url);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _f,
      builder: (context, snap) {
        final b = snap.data;
        if (snap.connectionState != ConnectionState.done) {
          return Container(height: 170, color: const Color(0x14FFFFFF), alignment: Alignment.center, child: const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4, color: _sky)));
        }
        if (b == null) {
          return InkWell(
            onTap: () => setState(() => _f = Notices.image(widget.url)),
            child: Container(height: 110, color: const Color(0x14FFFFFF), alignment: Alignment.center, child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.broken_image_outlined, color: _dim, size: 30),
              const SizedBox(height: 4),
              Text('عکس بارگذاری نشد؛ لمس کن تا دوباره تلاش شود', style: _t(11.5, color: _dim, w: FontWeight.w500)),
            ])),
          );
        }
        return GestureDetector(
          onTap: () => showDialog<void>(
            context: context,
            builder: (ctx) => Dialog(
              backgroundColor: Colors.black,
              insetPadding: EdgeInsets.zero,
              child: Stack(children: [
                Positioned.fill(child: InteractiveViewer(minScale: 1, maxScale: 5, child: Image.memory(b, fit: BoxFit.contain))),
                Positioned(top: 8, right: 8, child: IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close_rounded, color: Colors.white, size: 28))),
              ]),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: Image.memory(b, fit: BoxFit.cover, width: double.infinity, gaplessPlayback: true, errorBuilder: (_, __, ___) => const SizedBox(height: 90)),
          ),
        );
      },
    );
  }
}

// ====================================================================== پاپ‌آپ اعلان جدید

bool _popupOpen = false;

/// اگر ادمین اعلانی با «نمایش پاپ‌آپ» گذاشته و کاربر هنوز ندیده، یک‌بار با ظاهر شیک نشان می‌دهد.
Future<void> promptNoticePopup(BuildContext context) async {
  if (_popupOpen) return;
  final n = Notices.nextPopup();
  if (n == null || !context.mounted) return;
  if (ModalRoute.of(context)?.isCurrent != true) return; // روی پنجره/صفحه‌ی دیگر باز نشود
  _popupOpen = true;
  Notices.popupShown(n);
  try {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'close',
      barrierColor: const Color(0xCC02050F),
      transitionDuration: const Duration(milliseconds: 260),
      transitionBuilder: (ctx, a, _, child) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.92, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutBack)), child: child)),
      pageBuilder: (ctx, _, __) => SafeArea(
        child: Center(
          child: Material(
            color: Colors.transparent,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
                child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    NoticeCard(notice: n, inDialog: true),
                    const SizedBox(height: 12),
                    _SoftButton(label: 'باشه، متوجه شدم', onTap: () => Navigator.of(ctx).pop()),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  } finally {
    _popupOpen = false;
    unawaited(Notices.markRead(n.id));
  }
}
