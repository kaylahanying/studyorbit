part of '../app.dart';

/// Artwork stays anchored to the bottom right as the task title wraps.
class _Observatory extends CustomPainter {
  const _Observatory();
  static const _sky = Color(0xFF302F79),
      _light = Color(0xFFFFE5A8),
      _shade = Color(0xFF343679),
      _ridge = Color(0xFF1B2251);

  @override
  void paint(Canvas c, Size size) {
    final rect = Offset.zero & size;
    c.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4544AA), Color(0xFF7973D8), Color(0xFFFBB99B)],
          stops: [0, .52, .91],
        ).createShader(rect),
    );
    final scale = math.min(size.height / 220, size.width / 480);
    c.save();
    c.translate(size.width - 520 * scale, size.height - 220 * scale);
    c.scale(scale);
    final paint = Paint();
    void circle(double x, double y, double radius, Color color) =>
        c.drawCircle(Offset(x, y), radius, paint..color = color);
    void box(
      double x,
      double y,
      double w,
      double h,
      Color color, [
      double radius = 0,
    ]) => c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y, w, h),
        Radius.circular(radius),
      ),
      paint..color = color,
    );
    void shape(Path path, Color color) =>
        c.drawPath(path..close(), paint..color = color);
    for (final (x, y, r) in const [(305.0, 48.0, 47.0), (305.0, 48.0, 35.0)]) {
      circle(x, y, r, const Color(0x10FFF1CC));
    }
    circle(305, 48, 24, const Color(0xFFFFEDBD));
    const star = Color(0xFFFFF3D7);
    for (final p in const [
      Offset(139, 40),
      Offset(185, 78),
      Offset(218, 21),
      Offset(259, 57),
      Offset(342, 20),
      Offset(357, 73),
      Offset(374, 41),
      Offset(405, 53),
      Offset(494, 33),
      Offset(453, 18),
      Offset(478, 85),
      Offset(265, 91),
      Offset(230, 73),
      Offset(154, 94),
    ]) {
      circle(p.dx, p.dy, 1.3, star);
    }
    for (final p in const [
      Offset(211, 53),
      Offset(344, 94),
      Offset(392, 23),
      Offset(492, 67),
    ]) {
      c.save();
      c.translate(p.dx, p.dy);
      shape(
        Path()
          ..moveTo(0, -7)
          ..quadraticBezierTo(1, -1, 5, 0)
          ..quadraticBezierTo(1, 1, 0, 7)
          ..quadraticBezierTo(-1, 1, -5, 0)
          ..quadraticBezierTo(-1, -1, 0, -7),
        star,
      );
      c.restore();
    }
    // Clouds, distant peaks and the valley below the observatory.
    for (final (x, y, w) in const [
      (148.0, 98.0, 64.0),
      (229.0, 104.0, 26.0),
      (285.0, 85.0, 46.0),
      (465.0, 104.0, 62.0),
    ]) {
      box(x, y, w, 3, const Color(0x66FFEAC6), 2);
      box(x + 14, y - 5, w * .6, 2, const Color(0x44FFEAC6), 2);
    }
    shape(
      Path()
        ..moveTo(0, 137)
        ..lineTo(112, 103)
        ..lineTo(202, 142)
        ..lineTo(259, 112)
        ..lineTo(275, 119)
        ..lineTo(304, 102)
        ..lineTo(381, 146)
        ..lineTo(470, 113)
        ..lineTo(520, 125)
        ..lineTo(520, 220)
        ..lineTo(0, 220),
      const Color(0xFF9C83C2),
    );
    shape(
      Path()
        ..moveTo(0, 163)
        ..lineTo(141, 128)
        ..lineTo(249, 173)
        ..lineTo(318, 134)
        ..lineTo(329, 138)
        ..lineTo(389, 115)
        ..lineTo(520, 164)
        ..lineTo(520, 220)
        ..lineTo(0, 220),
      const Color(0xFF7065AD),
    );
    shape(
      Path()
        ..moveTo(0, 170)
        ..quadraticBezierTo(88, 113, 230, 167)
        ..lineTo(341, 198)
        ..lineTo(341, 220)
        ..lineTo(0, 220),
      const Color(0xFF4D4C99),
    );
    void pine(double x, double y, double h, Color shade) {
      final w = h * .23;
      shape(
        Path()
          ..moveTo(x, y - h)
          ..lineTo(x + w * .65, y - h * .53)
          ..lineTo(x + w * .36, y - h * .55)
          ..lineTo(x + w * .87, y - h * .28)
          ..lineTo(x + w * .45, y - h * .31)
          ..lineTo(x + w, y)
          ..lineTo(x - w, y)
          ..lineTo(x - w * .45, y - h * .31)
          ..lineTo(x - w * .87, y - h * .28)
          ..lineTo(x - w * .36, y - h * .55)
          ..lineTo(x - w * .65, y - h * .53),
        shade,
      );
    }

    for (var i = 0; i < 21; i++) {
      final x = 278.0 + i * 13;
      pine(x, 188 - i * 1.5, 31 + (i * 19 % 28).toDouble(), _shade);
    }
    // Telescope, copper dome, curved shadow and lit windows.
    c.save();
    c.translate(405, 105);
    c.rotate(-.86);
    box(0, -8, 69, 16, _ridge, 3);
    box(40, -8, 23, 5, const Color(0xFF8889E3), 2);
    box(64, -11, 8, 22, _ridge, 2);
    box(70, -10, 3, 20, _light, 1);
    c.restore();
    box(369, 108, 76, 56, const Color(0xFFDFB9AF));
    box(402, 108, 43, 56, const Color(0xFF6860A5));
    box(369, 111, 76, 8, const Color(0x66463872));
    for (var i = 0; i < 5; i++) {
      final x = 374.0 + i * 14;
      box(x, 127, 9, 16, _shade, 3);
      box(x + 1, 128, 7, 12, _light, 2);
      box(x + 1, 133, 7, 1.5, _shade);
    }
    shape(
      Path()
        ..moveTo(365, 109)
        ..cubicTo(365, 56, 449, 56, 449, 109),
      const Color(0xFFFCBF96),
    );
    shape(
      Path()
        ..moveTo(385, 109)
        ..cubicTo(385, 60, 439, 54, 449, 109),
      const Color(0xFF9789DC),
    );
    shape(
      Path()
        ..moveTo(410, 109)
        ..quadraticBezierTo(410, 84, 397, 71)
        ..quadraticBezierTo(422, 64, 435, 109),
      _shade,
    );
    box(361, 106, 92, 8, _ridge, 4);
    box(364, 106, 43, 2, const Color(0xFFFFD5A3), 1);
    shape(
      Path()
        ..moveTo(147, 220)
        ..cubicTo(265, 218, 313, 146, 397, 149)
        ..quadraticBezierTo(480, 141, 520, 173)
        ..lineTo(520, 220),
      _shade,
    );
    shape(
      Path()
        ..moveTo(285, 220)
        ..cubicTo(365, 156, 434, 191, 520, 130)
        ..lineTo(520, 220),
      _ridge,
    );
    for (final (x, y, h) in const [
      (257.0, 210.0, 43.0),
      (285.0, 218.0, 69.0),
      (304.0, 208.0, 46.0),
      (322.0, 209.0, 62.0),
      (460.0, 180.0, 57.0),
      (490.0, 184.0, 90.0),
      (516.0, 170.0, 65.0),
    ]) {
      pine(x, y, h, _ridge);
    }
    shape(
      Path()
        ..moveTo(0, 182)
        ..quadraticBezierTo(160, 160, 344, 220)
        ..lineTo(0, 220),
      _ridge,
    );
    c.restore();
    final fade = (size.width - 315 * scale) / size.width;
    c.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: const [_sky, Color(0xF0302F79), Color(0x00302F79)],
          stops: [0, fade, 1 - 110 * scale / size.width],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Observatory oldDelegate) => false;
}
