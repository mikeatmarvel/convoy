import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../state/models.dart';
import '../theme.dart';

/// Draws Convoy's MapPin (design system) into PNG bytes for Apple Maps annotations:
/// a 22px dot with a 3px white ring, a 40px halo at 22%, the initial, and the name below.
/// The dot sits at the exact center of the image, so the marker anchor is (0.5, 0.5).
class PinIcons {
  PinIcons(this.pixelRatio);
  final double pixelRatio;

  final _cache = <String, Uint8List>{};
  final _pending = <String>{};

  static Color colorFor(Pin p, int now) {
    if (p.isMe) return PinColors.me;
    if (p.kind == PinKind.person) return PinColors.person;
    final chosen = carColor(p.color);
    if (chosen != null) return chosen; // the owner's pick, same on every phone and car
    return p.isMoving(now) ? PinColors.carMoving : PinColors.carParked;
  }

  static Color? carColor(String? hex) {
    if (hex == null || hex.length != 7) return null;
    final v = int.tryParse(hex.substring(1), radix: 16);
    return v == null ? null : Color(0xFF000000 | v);
  }

  String keyFor(Pin p, int now, bool dark) => '${p.label}|${colorFor(p, now).toARGB32()}|$dark';

  Uint8List? pin(Pin p, int now, bool dark) => _cache[keyFor(p, now, dark)];

  /// Builds any missing icons, then calls [onReady] once if something new was drawn.
  Future<void> ensurePins(Iterable<Pin> pins, int now, bool dark, VoidCallback onReady) async {
    var added = false;
    for (final p in pins) {
      final key = keyFor(p, now, dark);
      if (_cache.containsKey(key) || !_pending.add(key)) continue;
      final color = colorFor(p, now);
      _cache[key] = await _drawPin(
        initial: p.name.isEmpty ? '?' : p.name.characters.first.toUpperCase(),
        label: p.label,
        color: color,
        dark: dark,
      );
      _pending.remove(key);
      added = true;
    }
    if (added) onReady();
  }

  Uint8List? place(Place pl, bool dark) => _cache['place|${pl.name}|$dark'];

  Future<void> ensurePlaces(Iterable<Place> places, bool dark, VoidCallback onReady) async {
    var added = false;
    for (final pl in places) {
      final key = 'place|${pl.name}|$dark';
      if (_cache.containsKey(key) || !_pending.add(key)) continue;
      _cache[key] = await _drawText(pl.name, dark ? ConvoyColors.dark.placeInk : ConvoyColors.light.placeInk, dark);
      _pending.remove(key);
      added = true;
    }
    if (added) onReady();
  }

  TextPainter _label(String text, Color color, {Paint? stroke}) => TextPainter(
        text: TextSpan(
          text: text,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 13,
            height: 16 / 13,
            fontWeight: FontWeight.w700,
            color: stroke == null ? color : null,
            foreground: stroke,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 160);

  Paint _halo(bool dark) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 4
    ..strokeJoin = StrokeJoin.round
    ..color = dark ? ConvoyColors.dark.surface : ConvoyColors.light.surface;

  Future<Uint8List> _drawPin({required String initial, required String label, required Color color, required bool dark}) async {
    const haloR = 20.0, dotR = 11.0, ring = 3.0, gap = 2.0;
    final ink = dark ? ConvoyColors.dark.ink : ConvoyColors.light.ink;
    final fill = _label(label, ink);
    final halo = _label(label, ink, stroke: _halo(dark));
    final below = gap + fill.height + 2;
    final w = math.max(haloR * 2, fill.width + 8);
    final h = (haloR + below) * 2; // symmetric, so the dot is the image center
    final c = Offset(w / 2, h / 2);

    return _render(w, h, (canvas) {
      canvas.drawCircle(c, haloR, Paint()..color = color.withValues(alpha: 0.22));
      canvas.drawCircle(c, dotR + ring, Paint()..color = PinColors.ring);
      canvas.drawCircle(c, dotR, Paint()..color = color);
      final letter = TextPainter(
        text: TextSpan(
          text: initial,
          style: GoogleFonts.plusJakartaSans(fontSize: 11, fontWeight: FontWeight.w700, color: PinColors.on(color)),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      letter.paint(canvas, c - Offset(letter.width / 2, letter.height / 2));
      final at = Offset(c.dx - fill.width / 2, c.dy + haloR + gap);
      halo.paint(canvas, at);
      fill.paint(canvas, at);
    });
  }

  Future<Uint8List> _drawText(String text, Color color, bool dark) async {
    final fill = _label(text, color);
    final halo = _label(text, color, stroke: _halo(dark));
    final w = fill.width + 8, h = fill.height + 4;
    return _render(w, h, (canvas) {
      halo.paint(canvas, const Offset(4, 2));
      fill.paint(canvas, const Offset(4, 2));
    });
  }

  Future<Uint8List> _render(double w, double h, void Function(Canvas) draw) async {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)..scale(pixelRatio);
    draw(canvas);
    final img = await rec.endRecording().toImage((w * pixelRatio).ceil(), (h * pixelRatio).ceil());
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }
}
