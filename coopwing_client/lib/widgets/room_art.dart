import 'package:flutter/material.dart';

/// Small, original pixel illustrations on a 40 × 32 grid. Use integer physical
/// pixels so the edges stay crisp at fractional Windows display scales.
class RoomArt extends StatelessWidget {
  const RoomArt({super.key, required this.create, required this.width});
  final bool create;
  final double width;

  @override
  Widget build(BuildContext context) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final scale = (width * ratio / 40).floor().clamp(1, 8) / ratio;
    return SizedBox(
      width: width,
      child: Center(
        child: CustomPaint(
          size: Size(40 * scale, 32 * scale),
          painter: _PixelArt(create),
        ),
      ),
    );
  }
}

class _PixelArt extends CustomPainter {
  const _PixelArt(this.create);
  final bool create;

  @override
  void paint(Canvas canvas, Size size) {
    final brush = Paint()..isAntiAlias = false;
    const ink = Color(0xff594333);
    const cream = Color(0xfffff5e4);
    const shade = Color(0xffd4b999);
    const peach = Color(0xffd57a4a);
    const sage = Color(0xff769886);
    const light = Color(0xfffffcf1);
    canvas.save();
    canvas.scale(size.width / 40);
    void rect(int x, int y, int w, int h, Color c) {
      canvas.drawRect(
        Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
        brush..color = c,
      );
    }

    void star(int x, int y, Color c) {
      rect(x - 2, y, 5, 1, c);
      rect(x, y - 2, 1, 5, c);
    }

    if (create) {
      // Twin grips, shoulder buttons, D-pad and face buttons.
      rect(6, 27, 27, 1, const Color(0x25594333));
      rect(9, 28, 21, 1, const Color(0x19594333));
      rect(9, 7, 7, 2, ink);
      rect(24, 7, 7, 2, ink);
      for (final (y, inset) in [
        (9, 9),
        (10, 7),
        (11, 6),
        (12, 6),
        (13, 5),
        (14, 5),
        (15, 5),
        (16, 4),
        (17, 4),
        (18, 4),
        (19, 3),
        (20, 3),
        (21, 3),
        (22, 3),
        (23, 3),
        (24, 4),
        (25, 5),
      ]) {
        final gap = y < 20 ? 0 : (y - 19) * 2 + 4;
        final width = (40 - gap) ~/ 2 - inset;
        for (final x in [inset, 40 - inset - width]) {
          rect(x, y, width, 1, ink);
          if (y != 9 && y != 25)
            rect(x + 1, y, width - 2, 1, y >= 22 ? shade : cream);
        }
      }
      rect(16, 10, 8, 10, cream);
      rect(12, 19, 16, 1, ink);
      rect(10, 10, 20, 1, light);
      rect(8, 11, 4, 1, light);
      rect(10, 13, 2, 6, ink);
      rect(8, 15, 6, 2, ink);
      rect(17, 16, 2, 1, ink);
      rect(21, 16, 2, 1, ink);
      for (final (x, y, c) in [(26, 16, sage), (30, 13, peach)]) {
        rect(x - 1, y, 4, 2, ink);
        rect(x, y - 1, 2, 4, ink);
        rect(x, y, 2, 2, c);
      }
      star(5, 5, cream);
      star(35, 9, ink);
      rect(29, 2, 2, 2, cream);
      rect(2, 13, 1, 1, ink);
    } else {
      // Doorway with a lit interior, a foreshortened door and an enter arrow.
      rect(7, 28, 29, 1, const Color(0x25594333));
      rect(12, 29, 19, 1, const Color(0x18594333));
      rect(12, 5, 19, 23, ink);
      rect(13, 6, 17, 21, shade);
      rect(14, 7, 15, 20, ink);
      rect(15, 8, 13, 18, cream);
      rect(15, 8, 13, 3, shade);
      rect(15, 11, 2, 15, shade);
      for (int x = 0; x < 9; x++) {
        final inset = x ~/ 3;
        rect(22 + x, 8 - inset, 1, 22 - inset, ink);
        if (x > 0 && x < 8)
          rect(
            22 + x,
            9 - inset,
            1,
            20 - inset,
            x == 7 ? peach : const Color(0xffefa677),
          );
      }
      rect(24, 17, 2, 2, ink);
      rect(7, 16, 11, 3, ink);
      for (int i = 0; i < 5; i++) {
        rect(13 + i, 12 + i, 3, 2, ink);
        rect(13 + i, 21 - i, 3, 2, ink);
      }
      star(6, 8, peach);
      star(35, 18, sage);
      rect(34, 5, 2, 2, shade);
      rect(8, 24, 2, 2, shade);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PixelArt oldDelegate) => create != oldDelegate.create;
}
