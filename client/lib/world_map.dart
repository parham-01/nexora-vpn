import 'dart:typed_data';
import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'dart:convert' show base64Decode;
import 'world_map_data.dart';

// نقشه‌ی واقعی کشورها (Natural Earth 1:50m، دامنه‌ی عمومی) از پروژه‌ی Blackdey.
// فایل assets/map/world50.bin قالب "SMAP" دارد؛ هر کشور یک ui.Path در واحد مرکاتور (x = lon به رادیان،
// y = -mercatorY تا شمال بالای صفحه باشد). دوربین فقط با transform حرکت می‌کند و هندسه دوباره ساخته نمی‌شود.

class MapCountry {
  final String iso;
  final ui.Path path;
  final ui.Rect bounds; // کل مرزها (برای cull)
  final ui.Rect home; // کادر اصلی کشور (برای قاب دوربین)
  final ui.Offset label; // نقطه‌ی نشانگر
  const MapCountry(this.iso, this.path, this.bounds, this.home, this.label);
}

class WorldMapData {
  final Map<String, MapCountry> countries;
  final List<MapCountry> list; // ترتیب ثابت رسم
  WorldMapData(this.countries) : list = (countries.values.toList()..sort((a, b) => a.iso.compareTo(b.iso)));
}

double mercX(double lon) => lon * pi / 180.0;
double mercY(double lat) => log(tan(pi / 4 + lat.clamp(-85.0, 85.0) * pi / 360.0));

class MapCamera {
  final double cx, cy, scale;
  const MapCamera(this.cx, this.cy, this.scale);
}

class WorldMapStore {
  static final ValueNotifier<WorldMapData?> ready = ValueNotifier<WorldMapData?>(null);
  static Future<void>? _job;

  static Future<void> preload() => _job ??= _load();

  static Future<void> _load() async {
    for (var i = 0; i < 3; i++) {
      try {
        final bd = ByteData.sublistView(base64Decode(kWorldMapB64));
        final d = _parse(bd);
        if (d.countries.isNotEmpty) {
          ready.value = d;
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(Duration(seconds: 4 * (i + 1)));
    }
    _job = null; // دفعه‌ی بعد دوباره تلاش شود
  }

  static WorldMapData _parse(ByteData bd) {
    var p = 0;
    final magic = String.fromCharCodes([bd.getUint8(0), bd.getUint8(1), bd.getUint8(2), bd.getUint8(3)]);
    if (magic != 'SMAP') throw const FormatException('bad map');
    p = 5; // magic + version
    final count = bd.getUint16(p, Endian.little);
    p += 2;
    int varint() {
      var r = 0, shift = 0;
      while (true) {
        final b = bd.getUint8(p++);
        r |= (b & 0x7F) << shift;
        if (b & 0x80 == 0) return r;
        shift += 7;
      }
    }

    int unzig(int v) => (v >> 1) ^ -(v & 1);
    int i32() {
      final v = bd.getInt32(p, Endian.little);
      p += 4;
      return v;
    }

    final paths = <String, ui.Path>{};
    final bounds = <String, ui.Rect>{};
    final homes = <String, ui.Rect>{};
    final labels = <String, ui.Offset>{};
    for (var n = 0; n < count; n++) {
      final iso = String.fromCharCodes([bd.getUint8(p), bd.getUint8(p + 1)]);
      p += 2;
      final lx = i32() / 100.0, ly = i32() / 100.0;
      final b0 = i32() / 100.0, b1 = i32() / 100.0, b2 = i32() / 100.0, b3 = i32() / 100.0;
      final rings = varint();
      final path = paths.putIfAbsent(iso, () => ui.Path());
      var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
      for (var r = 0; r < rings; r++) {
        final pts = varint();
        var x = 0, y = 0;
        for (var k = 0; k < pts; k++) {
          x += unzig(varint());
          y += unzig(varint());
          final px = mercX(x / 100.0);
          final py = mercY(y / 100.0);
          if (px < minX) minX = px;
          if (px > maxX) maxX = px;
          if (py < minY) minY = py;
          if (py > maxY) maxY = py;
          if (k == 0) {
            path.moveTo(px, -py);
          } else {
            path.lineTo(px, -py);
          }
        }
        path.close();
      }
      final rect = ui.Rect.fromLTRB(minX, -maxY, maxX, -minY);
      final old = bounds[iso];
      bounds[iso] = old == null ? rect : old.expandToInclude(rect);
      homes.putIfAbsent(iso, () => ui.Rect.fromLTRB(mercX(b0), -mercY(b3), mercX(b2), -mercY(b1)));
      labels.putIfAbsent(iso, () => ui.Offset(mercX(lx), -mercY(ly)));
    }
    final out = <String, MapCountry>{};
    paths.forEach((iso, path) {
      out[iso] = MapCountry(iso, path, bounds[iso]!, homes[iso]!, labels[iso]!);
    });
    return WorldMapData(out);
  }

  /// قاب دوربین: کشور با کمی همسایه دیده شود و کشور کمی چپ مرکز باشد (کارت اطلاعات سمت راست است).
  static MapCamera cameraFor(WorldMapData map, String focusIso, double w, double h) {
    final focus = map.countries[focusIso];
    final rect = focus?.home ?? const ui.Rect.fromLTRB(0.20, -1.10, 1.15, -0.45); // اروپا / خاورمیانه
    const minSpan = 0.55; // حدود ۳۰ درجه طول جغرافیایی
    final spanX = max(rect.width * 1.6, minSpan);
    final spanY = max(rect.height * 1.6, minSpan * 0.5);
    final scale = min(w / spanX, h / spanY);
    final anchor = focus?.label ?? rect.center;
    return MapCamera(anchor.dx + (w * 0.20) / scale, anchor.dy + (h * 0.02) / scale, scale);
  }
}

