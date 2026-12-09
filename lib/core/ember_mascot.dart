import 'package:flutter/material.dart';

import 'theme.dart';

/// Tactile warm-cream Ember flame mascot emblem inspired by the Muse design canvas.
class EmberMascot extends StatelessWidget {
  const EmberMascot({
    super.key,
    this.size = 42,
    this.showLabel = false,
  });

  final double size;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final emblem = SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _MascotPainter(dark: dark)),
    );
    if (!showLabel) return emblem;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        emblem,
        Transform.translate(
          offset: const Offset(0, -6),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3),
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: dark ? const Color(0xFF2A2F36) : const Color(0xFFECEEF0)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? 0.28 : 0.06),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Text(
              'Ember',
              style: TextStyle(
                fontSize: 12,
                height: 16 / 12,
                fontWeight: FontWeight.w600,
                color: p.ink,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MascotPainter extends CustomPainter {
  const _MascotPainter({required this.dark});
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // Soft ambient shadow beneath the mascot.
    canvas.drawOval(
      Rect.fromCenter(center: Offset(w * 0.5, h * 0.88), width: w * 0.62, height: h * 0.14),
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.35 : 0.12)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );

    // Rounded flame drop silhouette.
    final body = Path()
      ..moveTo(w * 0.50, h * 0.08)
      ..cubicTo(w * 0.63, h * 0.20, w * 0.82, h * 0.36, w * 0.82, h * 0.60)
      ..cubicTo(w * 0.82, h * 0.79, w * 0.69, h * 0.89, w * 0.50, h * 0.89)
      ..cubicTo(w * 0.31, h * 0.89, w * 0.18, h * 0.79, w * 0.18, h * 0.60)
      ..cubicTo(w * 0.18, h * 0.36, w * 0.37, h * 0.20, w * 0.50, h * 0.08)
      ..close();

    final fillPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFFFF5E4), Color(0xFFF3DEC0), Color(0xFFE6C8A0)],
      ).createShader(Rect.fromLTWH(0, 0, w, h));
    canvas.drawPath(body, fillPaint);

    // Subtle warm inner cheek highlight.
    canvas.drawOval(
      Rect.fromCenter(center: Offset(w * 0.42, h * 0.36), width: w * 0.22, height: h * 0.16),
      Paint()..color = Colors.white.withValues(alpha: 0.45),
    );

    // Gentle outline for crisp contrast on white canvas.
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = const Color(0xFFD6B58B).withValues(alpha: dark ? 0.45 : 0.75),
    );

    // Minimal dark eyes & subtle smile.
    final featurePaint = Paint()..color = const Color(0xFF2B241D);
    final eyeR = w * 0.042;
    canvas.drawCircle(Offset(w * 0.40, h * 0.56), eyeR, featurePaint);
    canvas.drawCircle(Offset(w * 0.60, h * 0.56), eyeR, featurePaint);

    // Soft blush dots.
    final blushPaint = Paint()..color = const Color(0xFFE78A68).withValues(alpha: 0.45);
    canvas.drawCircle(Offset(w * 0.32, h * 0.62), w * 0.045, blushPaint);
    canvas.drawCircle(Offset(w * 0.68, h * 0.62), w * 0.045, blushPaint);

    final smile = Path()
      ..moveTo(w * 0.455, h * 0.625)
      ..quadraticBezierTo(w * 0.50, h * 0.665, w * 0.545, h * 0.625);
    canvas.drawPath(
      smile,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xFF2B241D),
    );
  }

  @override
  bool shouldRepaint(covariant _MascotPainter old) => old.dark != dark;
}
