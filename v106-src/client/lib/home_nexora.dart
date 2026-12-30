import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'api.dart';
import 'error_center.dart';
import 'home_modern.dart' show homeHms;
import 'intro_page.dart';
import 'notices_page.dart' show NoticeBell;
import 'store.dart';
import 'vpn_service.dart';
import 'world_map.dart';

// طرح جدید صفحه‌ی خانه‌ی NEXORA (موبایل و دسکتاپ، همه‌ی سیستم‌عامل‌ها):
// دایره‌ی Connect، وضعیت اتصال، کارت سرور و آمار. هنگام اتصال هیچ صفحه/کارت جدیدی باز نمی‌شود؛
// فقط زیر دایره «در حال ساخت تونل…» و «در حال برقراری اتصال…» و «در حال تست پینگ…» نوشته می‌شود.

const Color kNxBg1 = Color(0xFF040B2A);
const Color kNxBg2 = Color(0xFF020618);
const Color kNxBlue = Color(0xFF1F6BFF);
const Color kNxCyan = Color(0xFF38B6FF);
const Color kNxGreen = Color(0xFF29E07F);
const Color kNxAmber = Color(0xFFFFC53D);
const Color kNxRed = Color(0xFFFF5A5F);
const Color kNxPanel = Color(0xFF0A1740);
const Color kNxPanelEdge = Color(0xFF22408F);

const String kNxConnectFailMsg = 'متصل نشد؛ اینترنت را بررسی کنید';

/// اگر اتصال برقرار نشد (یا پینگ از تونل برنگشت) نوتیف بالای صفحه نشان داده می‌شود.
void nxNotifyConnectFail(String? r) {
  if (r == null || r == 'cancelled' || r == 'busy') return;
  ErrorCenter.banner(kNxConnectFailMsg, error: true, seconds: 5);
}

// ---------------------------------------------------------------- پس‌زمینه

class NxBackdrop extends StatelessWidget {
  const NxBackdrop({super.key});

  @override
  Widget build(BuildContext context) => const RepaintBoundary(child: CustomPaint(painter: _BackdropPainter(), size: Size.infinite));
}

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter();

  @override
  void paint(Canvas canvas, Size s) {
    final r = Offset.zero & s;
    canvas.drawRect(r, Paint()..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [kNxBg1, kNxBg2]).createShader(r));
    // موج‌های آبی (مثل طرح)
    void wave(double y0, double amp, Color a, Color b, double shift) {
      final p = Path()..moveTo(0, s.height);
      p.lineTo(0, s.height * y0);
      p.cubicTo(s.width * 0.25, s.height * (y0 - amp) + shift, s.width * 0.55, s.height * (y0 + amp * 1.2), s.width, s.height * (y0 - amp * 0.4));
      p.lineTo(s.width, s.height);
      p.close();
      canvas.drawPath(p, Paint()..shader = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [a, b]).createShader(r));
    }

    wave(0.70, 0.10, const Color(0x331F6BFF), const Color(0x00112A7A), 0);
    wave(0.80, 0.08, const Color(0x44235BFF), const Color(0x00060F3A), 20);
    // درخشش بالا-راست
    canvas.drawCircle(Offset(s.width * 0.95, s.height * 0.05), s.shortestSide * 0.75,
        Paint()..shader = const RadialGradient(colors: [Color(0x401F6BFF), Color(0x00000000)]).createShader(Rect.fromCircle(center: Offset(s.width * 0.95, s.height * 0.05), radius: s.shortestSide * 0.75)));
    canvas.drawCircle(Offset(s.width * 0.05, s.height * 0.62), s.shortestSide * 0.6,
        Paint()..shader = const RadialGradient(colors: [Color(0x2E1F6BFF), Color(0x00000000)]).createShader(Rect.fromCircle(center: Offset(s.width * 0.05, s.height * 0.62), radius: s.shortestSide * 0.6)));
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

// ---------------------------------------------------------------- نوارهای متحرک ریز پشت دایره

/// نوارهای باریکِ نرم پشت دایره‌ی اتصال (مثل موج صدا)؛ کم‌افکت و سبک.
/// خاموش: آبی و آرام • در حال اتصال: سریع‌تر • وصل: سبز.
class NxBarsFx extends StatefulWidget {
  const NxBarsFx({super.key});

  @override
  State<NxBarsFx> createState() => _NxBarsFxState();
}

class _NxBarsFxState extends State<NxBarsFx> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 1));
  final ValueNotifier<double> _t = ValueNotifier(0);
  Phase _ph = VpnService.I.status.value.phase;
  double _speed = 0.6;
  double _last = 0;

  @override
  void initState() {
    super.initState();
    VpnService.I.status.addListener(_onStatus);
    _c.addListener(() {
      final now = _c.lastElapsedDuration?.inMicroseconds ?? 0;
      final sec = now / 1e6;
      final dt = (sec - _last).clamp(0.0, 0.1);
      _last = sec;
      _t.value += dt * _speed;
    });
    _c.repeat();
  }

  void _onStatus() {
    final ph = VpnService.I.status.value.phase;
    if (ph == _ph) return;
    _ph = ph;
    _speed = ph == Phase.connecting ? 2.4 : ph == Phase.on ? 1.0 : 0.6;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    VpnService.I.status.removeListener(_onStatus);
    _c.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = _ph == Phase.on ? kNxGreen : _ph == Phase.connecting ? kNxAmber : kNxCyan;
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(size: Size.infinite, painter: _BarsPainter(_t, col)),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.t, this.color) : super(repaint: t);
  final ValueNotifier<double> t;
  final Color color;

  @override
  void paint(Canvas canvas, Size s) {
    const gap = 9.0;
    final n = (s.width / gap).floor();
    if (n < 4) return;
    final cy = s.height * 0.31;
    final maxH = s.height * 0.20;
    final tt = t.value;
    final paint = Paint()..strokeCap = StrokeCap.round..strokeWidth = 2.6;
    final ox = (s.width - (n - 1) * gap) / 2;
    for (var i = 0; i < n; i++) {
      final x = ox + i * gap;
      final u = (x / s.width - 0.5) * 2; // -1..1
      final env = exp(-u * u * 1.6); // وسط بلندتر
      final w1 = (sin(tt * 2.1 + i * 0.37) + 1) / 2;
      final w2 = (sin(tt * 1.3 - i * 0.19) + 1) / 2;
      final h = maxH * env * (0.12 + 0.88 * w1 * (0.45 + 0.55 * w2));
      paint.color = color.withOpacity(0.10 + 0.22 * env);
      canvas.drawLine(Offset(x, cy - h), Offset(x, cy + h), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BarsPainter o) => o.color != color;
}

// ---------------------------------------------------------------- هدر

class NxHeader extends StatelessWidget {
  const NxHeader({super.key, required this.openSettings, required this.onBell});
  final VoidCallback openSettings;
  final VoidCallback onBell;

  Widget _ic(IconData ic, VoidCallback onTap) => InkResponse(
        onTap: onTap,
        radius: 24,
        child: Padding(padding: const EdgeInsets.all(8), child: Icon(ic, color: const Color(0xFF6FA2FF), size: 28)),
      );

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(
        height: 56,
        child: Row(children: [
          Image.asset('assets/logo_mark.png', width: 46, height: 46, filterQuality: FilterQuality.medium),
          const SizedBox(width: 8),
          const Text('NEXORA', style: TextStyle(color: Colors.white, fontSize: 25, fontWeight: FontWeight.w600, letterSpacing: 1.2)),
          const Spacer(),
          TourTarget('home.premium', NoticeBell(onTap: onBell)),
          TourTarget('home.menu', _ic(Icons.settings_outlined, openSettings)),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- دایره‌ی Connect

class NxConnectCircle extends StatefulWidget {
  const NxConnectCircle({super.key, required this.phase, required this.onTap, this.size = 250});
  final Phase phase;
  final VoidCallback onTap;
  final double size;

  @override
  State<NxConnectCircle> createState() => _NxConnectCircleState();
}

class _NxConnectCircleState extends State<NxConnectCircle> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 2));

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant NxConnectCircle old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.phase == Phase.connecting) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.phase == Phase.on;
    final busy = widget.phase == Phase.connecting;
    final s = widget.size;
    final label = on ? 'Disconnect' : busy ? 'Disconnect' : 'Connect';
    return Directionality(
      textDirection: TextDirection.ltr,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox(
          width: s * 1.12,
          height: s * 1.12,
          child: Stack(alignment: Alignment.center, children: [
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _c,
                builder: (_, __) => CustomPaint(size: Size.square(s * 1.12), painter: _CirclePainter(on: on, busy: busy, t: _c.value)),
              ),
            ),
            Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.power_settings_new_rounded, color: Colors.white, size: s * 0.23),
              SizedBox(height: s * 0.02),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: Text(label, key: ValueKey(label), style: TextStyle(color: Colors.white, fontSize: s * 0.092, fontWeight: FontWeight.w500)),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _CirclePainter extends CustomPainter {
  _CirclePainter({required this.on, required this.busy, required this.t});
  final bool on, busy;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final R = size.width / 2;
    final c1 = on ? const Color(0xFF12B866) : kNxBlue;
    final c2 = on ? const Color(0xFF7CFFC4) : kNxCyan;
    // هاله
    canvas.drawCircle(c, R, Paint()..shader = RadialGradient(colors: [c1.withOpacity(0.0), c1.withOpacity(0.22), c1.withOpacity(0.0)], stops: const [0.70, 0.86, 1.0]).createShader(Rect.fromCircle(center: c, radius: R)));
    // حلقه‌ی نازک بیرونی
    canvas.drawCircle(c, R * 0.93, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.2..color = c2.withOpacity(0.22));
    // قرص داخلی
    final rIn = R * 0.80;
    canvas.drawCircle(c, rIn, Paint()..shader = RadialGradient(center: const Alignment(0, -0.25), colors: [on ? const Color(0xFF0B3A33) : const Color(0xFF0D1F66), const Color(0xFF040B2B)]).createShader(Rect.fromCircle(center: c, radius: rIn)));
    // حلقه‌ی اصلی
    final ringR = R * 0.82;
    final sw = R * 0.075;
    final rect = Rect.fromCircle(center: c, radius: ringR);
    final shader = SweepGradient(
      startAngle: 0,
      endAngle: 2 * pi,
      transform: GradientRotation(busy ? t * 2 * pi : -pi / 2),
      colors: busy ? [c1.withOpacity(0.08), c1, c2, c1.withOpacity(0.08)] : [c1, c2, c1, c2, c1],
      stops: busy ? const [0.0, 0.45, 0.75, 1.0] : null,
    ).createShader(rect);
    canvas.drawCircle(c, ringR, Paint()..style = PaintingStyle.stroke..strokeWidth = sw * 2.2..shader = shader..maskFilter = const ui.MaskFilter.blur(BlurStyle.normal, 14));
    canvas.drawCircle(c, ringR, Paint()..style = PaintingStyle.stroke..strokeWidth = sw..shader = shader);
    // لبه‌ی روشن داخلی
    canvas.drawCircle(c, ringR - sw * 0.62, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.2..color = c2.withOpacity(0.35));
  }

  @override
  bool shouldRepaint(covariant _CirclePainter o) => o.on != on || o.busy != busy || o.t != t;
}

// ---------------------------------------------------------------- وضعیت

class NxStatusPill extends StatelessWidget {
  const NxStatusPill({super.key, required this.phase});
  final Phase phase;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: VpnService.I.verifyListenable,
      builder: (_, __) {
        final hl = VpnService.I.health.value;
        final on = phase == Phase.on;
        // «Connected» فقط وقتی واقعاً وصل شده؛ تا تأیید نشده «Connecting…» می‌ماند
        final busy = phase == Phase.connecting || (on && hl != 2 && !VpnService.I.verified);
        final bad = on && hl == 2;
        final col = bad ? kNxRed : busy ? kNxAmber : kNxGreen;
        final t = bad ? 'Unstable' : busy ? 'Connecting…' : on ? 'Connected' : 'Disconnected';
        return Center(
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300),
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 11),
              decoration: BoxDecoration(
                color: const Color(0x14FFFFFF),
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: const Color(0x2EFFFFFF)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 13, height: 13, decoration: BoxDecoration(shape: BoxShape.circle, color: col, boxShadow: [BoxShadow(color: col.withOpacity(0.7), blurRadius: 8)])),
                const SizedBox(width: 12),
                Text(t, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w400)),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// زیر دایره: «در حال ساخت تونل…» ← «در حال برقراری اتصال…» ← «در حال تست پینگ…»
class NxTunnelStatus extends StatefulWidget {
  const NxTunnelStatus({super.key});

  @override
  State<NxTunnelStatus> createState() => _NxTunnelStatusState();
}

class _NxTunnelStatusState extends State<NxTunnelStatus> {
  Timer? _tick;
  DateTime? _t0;
  Phase _last = VpnService.I.status.value.phase;

  @override
  void initState() {
    super.initState();
    VpnService.I.status.addListener(_on);
    VpnService.I.health.addListener(_rebuild);
    VpnService.I.geo.addListener(_rebuild);
    VpnService.I.connectedMs.addListener(_rebuild);
    if (_last == Phase.connecting) _start();
  }

  @override
  void dispose() {
    VpnService.I.status.removeListener(_on);
    VpnService.I.health.removeListener(_rebuild);
    VpnService.I.geo.removeListener(_rebuild);
    VpnService.I.connectedMs.removeListener(_rebuild);
    _tick?.cancel();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _start() {
    _t0 = DateTime.now();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(milliseconds: 500), (_) => _rebuild());
  }

  void _on() {
    final ph = VpnService.I.status.value.phase;
    if (ph == _last) return;
    _last = ph;
    if (ph == Phase.connecting) {
      _start();
    } else if (ph == Phase.off) {
      _tick?.cancel();
    }
    _rebuild();
  }

  String? _text() {
    final ph = VpnService.I.status.value.phase;
    if (ph == Phase.connecting) {
      final s = DateTime.now().difference(_t0 ?? DateTime.now()).inSeconds;
      return s < 4 ? 'در حال ساخت تونل…' : 'در حال برقراری اتصال…';
    }
    if (ph == Phase.on && (VpnService.I.health.value == 0 || (!VpnService.I.verified && VpnService.I.health.value != 2))) {
      _tick ??= Timer.periodic(const Duration(milliseconds: 500), (_) => _rebuild());
      return 'در حال تست پینگ…';
    }
    if (ph == Phase.on) {
      _tick?.cancel();
      _tick = null;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = _text();
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: t == null
          ? const SizedBox(width: double.infinity, height: 0)
          : Directionality(
              textDirection: TextDirection.rtl,
              child: Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: Text(t, key: ValueKey(t), style: const TextStyle(color: Color(0xFF9DC2FF), fontSize: 15.5, fontWeight: FontWeight.w700)),
                  ),
                  const SizedBox(height: 10),
                  const SizedBox(
                    width: 150,
                    child: ClipRRect(
                      borderRadius: BorderRadius.all(Radius.circular(4)),
                      child: LinearProgressIndicator(minHeight: 3.5, color: kNxCyan, backgroundColor: Color(0x331F6BFF)),
                    ),
                  ),
                ]),
              ),
            ),
    );
  }
}

// ---------------------------------------------------------------- کارت سرور

class NxServerCard extends StatelessWidget {
  const NxServerCard({super.key, required this.onTap, this.dropdown = false});
  final VoidCallback onTap;
  final bool dropdown;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([Store.config, VpnService.I.pingCacheRev, VpnService.I.connectedMs, VpnService.I.status]),
      builder: (context, _) {
        final cfg = Store.config.value;
        final sid = Store.serverId;
        final auto = cfg == null || sid.isEmpty || sid.startsWith('loc:');
        final code = cfg == null ? '' : '${cfg['code'] ?? ''}';
        final on = VpnService.I.status.value.phase == Phase.on;
        final title = auto ? 'خودکار' : cfgTitle(cfg!);
        int? ms;
        if (on) {
          final v = VpnService.I.connectedMs.value;
          if (Api.validPing(v)) ms = v;
        } else if (!auto) {
          final v = VpnService.I.pingCache['${cfg!['id']}'];
          if (v != null && Api.validPing(v)) ms = v;
        } else {
          for (final v in VpnService.I.pingCache.values) {
            if (Api.validPing(v) && (ms == null || v < ms)) ms = v;
          }
        }
        return GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: kNxPanel.withOpacity(0.78),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: kNxPanelEdge.withOpacity(0.55)),
            ),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Row(children: [
                Container(
                  width: 50,
                  height: 50,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x221F6BFF)),
                  child: !auto && code.length == 2 ? Text(flagOf(code), style: const TextStyle(fontSize: 30)) : const Icon(Icons.public_rounded, color: kNxCyan, size: 30),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.rtl, style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w500)),
                    const SizedBox(height: 3),
                    Text(ms != null ? '$ms ms' : '— ms', style: const TextStyle(color: Color(0xFFAFC3F5), fontSize: 15)),
                  ]),
                ),
                Icon(dropdown ? Icons.keyboard_arrow_down_rounded : Icons.chevron_right_rounded, color: const Color(0xFF9DB4FF), size: 32),
              ]),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------- آمار

class NxStatsRow extends StatelessWidget {
  const NxStatsRow({super.key});

  @override
  Widget build(BuildContext context) {
    // فقط زمان اتصال؛ حجم، دانلود و آپلود از اپ کاربر برداشته شد
    return ValueListenableBuilder<VpnStatus>(
      valueListenable: VpnService.I.status,
      builder: (_, st, __) {
        final on = st.phase == Phase.on;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          decoration: BoxDecoration(
            color: kNxPanel.withOpacity(0.72),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: kNxPanelEdge.withOpacity(0.45)),
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Icon(Icons.schedule_rounded, color: kNxBlue, size: 26),
              const SizedBox(width: 12),
              Text(homeHms(on ? st.seconds : 0), style: TextStyle(color: on ? Colors.white : const Color(0xFFAFC3F5), fontSize: 22, fontWeight: FontWeight.w500, letterSpacing: 1)),
              const SizedBox(width: 10),
              const Text('Time', style: TextStyle(color: Color(0xFFAFC3F5), fontSize: 14.5)),
            ]),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------- نقشه‌ی نقطه‌ای (دسکتاپ)

class NxDotMap extends StatefulWidget {
  const NxDotMap({super.key});

  @override
  State<NxDotMap> createState() => _NxDotMapState();
}

List<Offset>? _dotCache; // نقاط خشکی در دامنه‌ی ۰..۱
double _dotAspect = 150 / 84;

class _NxDotMapState extends State<NxDotMap> {
  @override
  void initState() {
    super.initState();
    WorldMapStore.ready.addListener(_build);
    WorldMapStore.preload();
    Future<void>.delayed(const Duration(milliseconds: 350), () {
      if (mounted) _build();
    });
  }

  @override
  void dispose() {
    WorldMapStore.ready.removeListener(_build);
    super.dispose();
  }

  void _build() {
    if (_dotCache != null) return;
    final map = WorldMapStore.ready.value;
    if (map == null) return;
    const cols = 150;
    final x0 = -pi, x1 = pi;
    final yTop = -mercY(78), yBot = -mercY(-57);
    final step = (x1 - x0) / cols;
    final rows = ((yBot - yTop) / step).floor();
    final pts = <Offset>[];
    for (var r = 0; r < rows; r++) {
      for (var c = 0; c < cols; c++) {
        final p = Offset(x0 + (c + 0.5) * step, yTop + (r + 0.5) * step);
        for (final k in map.list) {
          if (!k.bounds.contains(p)) continue;
          if (k.path.contains(p)) {
            pts.add(Offset((c + 0.5) / cols, (r + 0.5) / rows));
            break;
          }
        }
      }
    }
    _dotAspect = cols / rows;
    _dotCache = pts;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final d = _dotCache;
    if (d == null) return const SizedBox.expand();
    return IgnorePointer(child: RepaintBoundary(child: CustomPaint(size: Size.infinite, painter: _DotPainter(d))));
  }
}

class _DotPainter extends CustomPainter {
  _DotPainter(this.pts);
  final List<Offset> pts;

  @override
  void paint(Canvas canvas, Size s) {
    final paint = Paint()..color = const Color(0xFF2B4FB0).withOpacity(0.55);
    final rad = max(1.1, s.width / 150 * 0.28);
    final pad = s.width * 0.02;
    final w = s.width - pad * 2, h = s.height - pad * 2;
    final ar = _dotAspect;
    var dw = w, dh = w / ar;
    if (dh > h) {
      dh = h;
      dw = h * ar;
    }
    final ox = (s.width - dw) / 2, oy = (s.height - dh) / 2;
    for (final p in pts) {
      canvas.drawCircle(Offset(ox + p.dx * dw, oy + p.dy * dh), rad, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _DotPainter o) => o.pts != pts;
}
