import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'api.dart';
import 'country_names_fa.dart';
import 'store.dart';
import 'vpn_service.dart';
import 'world_map.dart';

const Color _kSea = Color(0xFF1A2E39);
const Color _kLand = Color(0xFF474B4F);
const Color _kBorder = Color(0xFF22353F);
const Color _kGreen = Color(0xFF5BA37F);
const Color _kGlow = Color(0xFF7DF0B5);
const Color _kCard = Color(0xFF25404B);

class DotMapHero extends StatelessWidget {
  final bool on;
  final bool busy;
  final double height;
  const DotMapHero({super.key, required this.on, required this.busy, this.height = 250});

  @override
  Widget build(BuildContext context) => HomeMapCard(on: on, busy: busy, height: height);
}

class HomeMapCard extends StatefulWidget {
  final bool on;
  final bool busy;
  final double height;
  // حالت «آی‌پی من»: نقشه فقط موقعیت [geo] را نشان می‌دهد (بدون پایش خودکار و بدون وابستگی به وضعیت VPN)
  final bool fixed;
  final Geo? geo;
  final double? lat, lon;
  final bool loading;
  final VoidCallback? onTap;
  const HomeMapCard({
    super.key,
    required this.on,
    required this.busy,
    this.height = 250,
    this.fixed = false,
    this.geo,
    this.lat,
    this.lon,
    this.loading = false,
    this.onTap,
  });

  @override
  State<HomeMapCard> createState() => _HomeMapCardState();
}

class _HomeMapCardState extends State<HomeMapCard> with SingleTickerProviderStateMixin {
  late final Ticker _tk;
  final ValueNotifier<int> _rev = ValueNotifier<int>(0); // هر فریم: پالس نشانگر و خط مسیر
  final ValueNotifier<int> _camRev = ValueNotifier<int>(0); // فقط وقتی خود نقشه عوض شد (دوربین/هایلایت)
  final ValueNotifier<int> _ui = ValueNotifier<int>(0);
  late final _MapLayer _mapLayer = _MapLayer(this);
  late final _MarkerLayer _markerLayer = _MarkerLayer(this);
  double _t = 0;
  double _cx = 0, _cy = 0, _sc = 1;
  bool _camInit = false, _settled = false, _sized = false;
  Size _size = const Size(360, 250);
  Geo? _homeGeo;
  String _homeIso = '', _destIso = '';
  String _destCode = '';
  bool _fetching = false;
  Timer? _poll;
  Geo? _liveGeo;

  @override
  void initState() {
    super.initState();
    _loadHome();
    WorldMapStore.preload();
    WorldMapStore.ready.addListener(_onState);
    VpnService.I.status.addListener(_onStatus);
    VpnService.I.geo.addListener(_onState);
    VpnService.I.homeRev.addListener(_onHome);
    _tk = createTicker(_onTick)..start();
    _fetchHome();
    _onState();
    if (!widget.fixed) _poll = Timer.periodic(const Duration(seconds: 5), (_) => _pollIp());
  }

  void _loadHome() {
    final c = Store.getStr('homeGeoCode');
    if (c.length == 2) {
      _homeGeo = Geo(Store.getStr('homeGeoIp'), Store.getStr('homeGeoName'), c.toUpperCase(), city: Store.getStr('homeGeoCity'));
    }
  }

  Future<void> _saveHome(Geo g) async {
    await Store.setStr('homeGeoCode', g.code.toUpperCase());
    await Store.setStr('homeGeoIp', g.ip);
    await Store.setStr('homeGeoName', g.country);
    await Store.setStr('homeGeoCity', g.city);
  }

  Geo _norm(Geo g) => Geo(g.ip, g.country, g.code.toUpperCase(), city: g.city, region: g.region, dbCode: g.dbCode, cfCode: g.cfCode);

  Future<void> _pollIp() async {
    if (!mounted || _fetching || widget.fixed) return;
    final ph = VpnService.I.status.value.phase;
    if (ph == Phase.connecting) return;
    _fetching = true;
    try {
      final g = await Api.geo(proxy: ph == Phase.on ? VpnService.I.exitProxy : null, attempts: 1);
      if (!mounted) return;
      final now = VpnService.I.status.value.phase;
      // اگر وسط بررسی وضعیت اتصال عوض شد نتیجه کنار گذاشته می‌شود (IP شبکه‌ی خود کاربر به‌جای خروجی نشان داده نشود)
      if (g != null && g.code.length == 2 && now == ph) {
        if (ph == Phase.on) {
          _liveGeo = _norm(g);
        } else {
          _homeGeo = _norm(g);
          await _saveHome(_homeGeo!);
        }
        _onState();
      }
    } catch (_) {}
    _fetching = false;
  }

  @override
  void didUpdateWidget(covariant HomeMapCard old) {
    super.didUpdateWidget(old);
    _recalc();
    // تغییر هایلایت وسط build اعلام نمی‌شود؛ بعد از فریم نقشه دوباره رسم می‌شود
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _camRev.value++;
      _ui.value++;
    });
  }

  @override
  void dispose() {
    WorldMapStore.ready.removeListener(_onState);
    VpnService.I.status.removeListener(_onStatus);
    VpnService.I.geo.removeListener(_onState);
    VpnService.I.homeRev.removeListener(_onHome);
    _poll?.cancel();
    _tk.dispose();
    _rev.dispose();
    _camRev.dispose();
    _ui.dispose();
    super.dispose();
  }

  void _onStatus() {
    if (VpnService.I.status.value.phase == Phase.off) {
      Future<void>.delayed(const Duration(milliseconds: 1800), () {
        if (mounted) _fetchHome(force: true);
      });
    }
    _onState();
  }

  void _onHome() {
    _loadHome();
    _onState();
  }

  Future<void> _fetchHome({bool force = false}) async {
    if (_fetching || widget.fixed) return;
    if (VpnService.I.status.value.phase != Phase.off) return;
    if (!force && _homeGeo != null && _homeGeo!.ip.isNotEmpty) return;
    _fetching = true;
    try {
      final g = await Api.geo(attempts: 2);
      if (g != null && g.code.length == 2 && VpnService.I.status.value.phase == Phase.off) {
        _homeGeo = _norm(g);
        await _saveHome(_homeGeo!);
        if (mounted) _onState();
      }
    } catch (_) {}
    _fetching = false;
  }

  String _currentDestCode() {
    final g = VpnService.I.geo.value;
    var code = g?.code ?? '';
    if (code.length != 2) {
      final c = Store.config.value;
      code = '${c?['code'] ?? ''}';
      if (code.length != 2) {
        final gc = Store.geoCache[Api.hostOf('${c?['link'] ?? ''}')];
        if (gc is List && gc.length == 2) code = '${gc[1]}';
      }
    }
    return code.length == 2 ? code.toUpperCase() : '';
  }

  void _onState() {
    _recalc();
    _camRev.value++;
    _ui.value++;
  }

  void _recalc() {
    if (widget.fixed) {
      final c = (widget.geo?.code ?? '').toUpperCase();
      _destCode = c.length == 2 ? c : '';
      _destIso = _destCode;
      _homeIso = '';
      return;
    }
    if (!widget.on) _liveGeo = null;
    _destCode = widget.on ? (_liveGeo?.code ?? _currentDestCode()) : '';
    _homeIso = (_homeGeo?.code ?? '').toUpperCase();
    _destIso = _destCode.toUpperCase();
  }

  bool _has(WorldMapData m, String iso) => iso.length == 2 && m.countries.containsKey(iso);

  /// کشوری که سبز می‌شود: خروجی (وقتی وصل است) یا کشور خود کاربر (وقتی وصل نیست).
  String _hiIso(WorldMapData m) {
    if (_has(m, _destIso)) return _destIso;
    return !widget.on && _has(m, _homeIso) ? _homeIso : '';
  }

  /// کشوری که دوربین رویش می‌ایستد.
  String _camIso(WorldMapData m) {
    if (_has(m, _destIso)) return _destIso;
    return _has(m, _homeIso) ? _homeIso : '';
  }

  void _onTick(Duration d) {
    final t = d.inMicroseconds / 1000000.0;
    final dt = (t - _t).clamp(0.0, 0.1).toDouble();
    _t = t;
    final map = WorldMapStore.ready.value;
    if (map != null && _sized) {
      final tg = WorldMapStore.cameraFor(map, _camIso(map), _size.width, _size.height);
      if (!_camInit) {
        _cx = tg.cx;
        _cy = tg.cy;
        _sc = tg.scale;
        _camInit = true;
        _settled = true;
        _camRev.value++;
      } else {
        final k = min(1.0, dt * 4.0);
        final nx = _cx + (tg.cx - _cx) * k;
        final ny = _cy + (tg.cy - _cy) * k;
        final ns = _sc * pow(tg.scale / _sc, k).toDouble();
        final close = (tg.cx - nx).abs() * ns < 0.4 && (tg.cy - ny).abs() * ns < 0.4 && (ns / tg.scale - 1).abs() < 0.002;
        if (close) {
          final changed = !_settled || _cx != tg.cx || _cy != tg.cy || _sc != tg.scale;
          _cx = tg.cx;
          _cy = tg.cy;
          _sc = tg.scale;
          _settled = true;
          if (changed) _camRev.value++;
        } else {
          _cx = nx;
          _cy = ny;
          _sc = ns;
          _settled = false;
          _camRev.value++;
        }
      }
    }
    _rev.value++;
  }

  Widget _info() {
    return ValueListenableBuilder<int>(
      valueListenable: _ui,
      builder: (_, __, ___) {
        final g = VpnService.I.geo.value;
        Geo? shown;
        if (widget.fixed) {
          shown = widget.geo;
        } else if (widget.on) {
          shown = _liveGeo ?? g;
        } else if (!widget.busy) {
          shown = _homeGeo;
        }
        final code = widget.fixed
            ? (shown?.code ?? '')
            : widget.on
                ? ((shown?.code.isNotEmpty == true) ? shown!.code : _destCode)
                : (_homeGeo?.code ?? '');
        final name = code.length == 2 ? countryFa(code, shown?.country ?? '') : (shown?.country ?? '');
        final ip = shown?.ip ?? '';
        final city = shown?.city ?? '';
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Container(
            width: 190,
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            decoration: BoxDecoration(
              color: _kCard.withOpacity(0.95),
              borderRadius: BorderRadius.circular(22),
              boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name.isEmpty ? '—' : name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(!widget.fixed && widget.on ? 'IP جدید شما' : 'IP شما', style: const TextStyle(color: Color(0xFFA7B6BD), fontSize: 16)),
                const SizedBox(height: 10),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ip.isEmpty
                        ? _Dots(t: _rev)
                        : Text(ip, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _kGlow, fontSize: 15, fontWeight: FontWeight.w700, letterSpacing: 0.3)),
                  ),
                ),
                if (city.isNotEmpty)
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(city, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFFA7B6BD), fontSize: 12.5)),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _hint() {
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: _kCard.withOpacity(0.88),
          borderRadius: BorderRadius.circular(20),
          boxShadow: const [BoxShadow(color: Color(0x44000000), blurRadius: 10, offset: Offset(0, 3))],
        ),
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            widget.loading
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: _kGlow))
                : const Icon(Icons.refresh_rounded, size: 16, color: _kGlow),
            const SizedBox(width: 6),
            Text(widget.loading ? 'در حال بررسی…' : 'لمس نقشه برای تازه‌سازی', style: const TextStyle(color: Color(0xFFD5E2E8), fontSize: 11.5, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final card = Container(
      height: widget.height,
      margin: const EdgeInsets.only(top: 6, bottom: 8),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(28), color: _kSea),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: Stack(children: [
          Positioned.fill(child: RepaintBoundary(child: CustomPaint(isComplex: true, painter: _mapLayer))),
          Positioned.fill(child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _markerLayer)))),
          Align(alignment: const Alignment(0.88, 0.78), child: _info()),
          if (widget.fixed) Positioned(top: 12, left: 12, child: _hint()),
        ]),
      ),
    );
    if (widget.onTap == null) return card;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: widget.onTap, child: card);
  }
}

class _Dots extends StatelessWidget {
  final ValueNotifier<int> t;
  const _Dots({required this.t});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: t,
      builder: (_, v, __) => Row(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < 3; i++)
          Container(
            width: 7,
            height: 7,
            margin: const EdgeInsets.only(right: 4),
            decoration: BoxDecoration(shape: BoxShape.circle, color: _kGlow.withOpacity(0.35 + 0.65 * (0.5 + 0.5 * sin(v * 0.12 - i * 0.9)))),
          ),
      ]),
    );
  }
}

/// لایه‌ی نقشه: کشورهای واقعی (Natural Earth). وقتی دوربین ثابت است یک Picture کش‌شده کشیده می‌شود؛
/// فقط هنگام حرکت دوربین مسیرها مستقیم رسم می‌شوند.
class _MapLayer extends CustomPainter {
  final _HomeMapCardState s;
  _MapLayer(this.s) : super(repaint: s._camRev);

  ui.Picture? _pic;
  String _key = '';

  @override
  bool shouldRepaint(covariant _MapLayer old) => true;

  void _fallback(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _kSea);
    final faint = Paint()
      ..color = _kBorder.withOpacity(0.55)
      ..strokeWidth = 1;
    for (var i = 1; i < 5; i++) {
      final y = size.height * i / 5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), faint);
    }
    for (var i = 1; i < 8; i++) {
      final x = size.width * i / 8;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), faint);
    }
  }

  void _draw(Canvas canvas, Size size, WorldMapData map, String hi) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _kSea);
    final sc = s._sc;
    final ox = size.width / 2 - s._cx * sc;
    final oy = size.height / 2 - s._cy * sc;
    final vis = Rect.fromLTRB(-ox / sc, -oy / sc, (size.width - ox) / sc, (size.height - oy) / sc);
    canvas.save();
    canvas.translate(ox, oy);
    canvas.scale(sc, sc);
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = _kLand;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.2 / sc
      ..color = _kBorder;
    MapCountry? lit;
    for (final c in map.list) {
      if (c.iso == 'AQ' || !c.bounds.overlaps(vis)) continue;
      if (c.iso == hi) {
        lit = c;
        continue;
      }
      canvas.drawPath(c.path, fill);
      canvas.drawPath(c.path, stroke);
    }
    // کشور هایلایت آخر کشیده می‌شود تا لبه‌اش روی مرز همسایه‌ها بنشیند
    if (lit != null) {
      fill.color = _kGreen;
      canvas.drawPath(lit.path, fill);
      canvas.drawPath(lit.path, stroke);
    }
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (w <= 0 || h <= 0) return;
    s._size = size;
    s._sized = true;
    final map = WorldMapStore.ready.value;
    if (map == null || !s._camInit) {
      _fallback(canvas, size);
      return;
    }
    final hi = s._hiIso(map);
    if (!s._settled) {
      _draw(canvas, size, map, hi);
      return;
    }
    final key = '${s._cx.toStringAsFixed(5)}|${s._cy.toStringAsFixed(5)}|${s._sc.toStringAsFixed(3)}|${w.round()}|${h.round()}|$hi|${identityHashCode(map)}';
    if (_pic == null || key != _key) {
      final rec = ui.PictureRecorder();
      _draw(Canvas(rec, Offset.zero & size), size, map, hi);
      _pic?.dispose();
      _pic = rec.endRecording();
      _key = key;
    }
    canvas.drawPicture(_pic!);
  }
}

/// لایه‌ی نشانگر: نقطه‌ی خروجی با پالس، و وقتی وصل است خط چین از کشور خود کاربر تا خروجی.
class _MarkerLayer extends CustomPainter {
  final _HomeMapCardState s;
  _MarkerLayer(this.s) : super(repaint: s._rev);

  @override
  bool shouldRepaint(covariant _MarkerLayer old) => true;

  void _dashed(Canvas c, Path p, Paint paint, double on, double off) {
    for (final m in p.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        c.drawPath(m.extractPath(d, min(d + on, m.length)), paint);
        d += on + off;
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final map = WorldMapStore.ready.value;
    if (map == null || !s._camInit) return;
    if (s.widget.fixed) {
      final sc0 = s._sc;
      final ox0 = size.width / 2 - s._cx * sc0;
      final oy0 = size.height / 2 - s._cy * sc0;
      final la = s.widget.lat, lo = s.widget.lon;
      Offset? pt;
      if (la != null && lo != null) {
        pt = Offset(mercX(lo) * sc0 + ox0, -mercY(la) * sc0 + oy0);
      } else if (s._has(map, s._destIso)) {
        final lb = map.countries[s._destIso]!.label;
        pt = Offset(lb.dx * sc0 + ox0, lb.dy * sc0 + oy0);
      }
      if (pt == null) return;
      final pp = (s._t * 0.6) % 1.0;
      canvas.drawCircle(pt, 5 + 18 * pp, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.4..color = _kGlow.withOpacity((1 - pp) * 0.55));
      canvas.drawCircle(pt, 11, Paint()..color = _kGlow.withOpacity(0.28)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
      canvas.drawCircle(pt, 4.8, Paint()..color = _kGlow);
      canvas.drawCircle(pt, 2, Paint()..color = Colors.white);
      return;
    }
    final dest = s._has(map, s._destIso) ? map.countries[s._destIso] : null;
    final home = s._has(map, s._homeIso) ? map.countries[s._homeIso] : null;
    final target = dest ?? home;
    if (target == null) return;
    final sc = s._sc;
    final ox = size.width / 2 - s._cx * sc;
    final oy = size.height / 2 - s._cy * sc;
    Offset scr(MapCountry c) => Offset(c.label.dx * sc + ox, c.label.dy * sc + oy);
    final t = s._t;

    if (s.widget.on && dest != null && home != null && dest.iso != home.iso) {
      final a = scr(home), b = scr(dest);
      final mid = Offset((a.dx + b.dx) / 2, min(a.dy, b.dy) - (a.dx - b.dx).abs() * 0.25 - 20);
      final route = Path()
        ..moveTo(a.dx, a.dy)
        ..quadraticBezierTo(mid.dx, mid.dy, b.dx, b.dy);
      _dashed(
        canvas,
        route,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round
          ..color = _kGlow.withOpacity(0.7),
        10,
        9,
      );
      canvas.drawCircle(a, 4.5, Paint()..color = _kGlow);
    }

    final c = scr(target);
    final p = ((t * 0.6)) % 1.0;
    canvas.drawCircle(c, 5 + 18 * p, Paint()..style = PaintingStyle.stroke..strokeWidth = 1.4..color = _kGlow.withOpacity((1 - p) * 0.55));
    canvas.drawCircle(c, 11, Paint()..color = _kGlow.withOpacity(0.28)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8));
    canvas.drawCircle(c, 4.8, Paint()..color = _kGlow);
    canvas.drawCircle(c, 2, Paint()..color = Colors.white);
  }
}
