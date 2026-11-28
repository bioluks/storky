import 'package:material_ui/material_ui.dart';

/// Storky mark (same geometry as assets/brand/logo.svg), drawn natively so
/// no SVG renderer dependency is needed.
class StorkyLogo extends StatelessWidget {
  const StorkyLogo({super.key, this.size = 64});
  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _LogoPainter());
}

class _LogoPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 512;
    canvas.scale(s);
    const rect = Rect.fromLTWH(0, 0, 512, 512);
    final grad = const LinearGradient(
      begin: Alignment(-0.6, -1),
      end: Alignment(0.1, 1),
      colors: [Color(0xFF00C2FF), Color(0xFF0066FF)],
    ).createShader(rect);
    final stroke = Paint()
      ..shader = grad
      ..style = PaintingStyle.stroke
      ..strokeWidth = 36
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Ring: arc from (392,112) counter-clockwise around (256,256) r=200 to (452,300).
    const c = Offset(256, 256);
    const r = 200.0;
    final start = (const Offset(392, 112) - c).direction;
    final end = (const Offset(452, 300) - c).direction;
    var sweep = end - start;
    // Large arc going the long way (counter-clockwise in screen space).
    while (sweep > 0) {
      sweep -= 2 * 3.141592653589793;
    }
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), start, sweep, false, stroke);

    final neck = Path()
      ..moveTo(226, 420)
      ..cubicTo(168, 372, 178, 318, 222, 290)
      ..cubicTo(264, 262, 262, 226, 236, 204)
      ..cubicTo(214, 184, 230, 150, 268, 150)
      ..lineTo(300, 150);
    canvas.drawPath(neck, stroke);

    final beakShader = const LinearGradient(colors: [Color(0xFF0A9BFF), Color(0xFF00C2FF)])
        .createShader(const Rect.fromLTRB(290, 132, 476, 168));
    final beak = Path()
      ..moveTo(290, 132)
      ..lineTo(470, 146)
      ..quadraticBezierTo(478, 150, 470, 154)
      ..lineTo(290, 168)
      ..close();
    canvas.drawPath(
        beak,
        Paint()
          ..shader = beakShader
          ..style = PaintingStyle.fill);
    canvas.drawPath(
        beak,
        Paint()
          ..shader = beakShader
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeJoin = StrokeJoin.round);

    canvas.drawCircle(const Offset(272, 186), 13, Paint()..color = const Color(0xFF0066FF));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
