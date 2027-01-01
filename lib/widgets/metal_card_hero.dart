import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// The signed-out landing hero: a brushed-metal Fareenn card with diamond
/// facets, floating on water. It bobs and tilts slowly, a light sweeps
/// across it, and ripples spread under its reflection.
class MetalCardHero extends StatefulWidget {
  final double width;
  const MetalCardHero({super.key, this.width = 320});

  @override
  State<MetalCardHero> createState() => _MetalCardHeroState();
}

class _MetalCardHeroState extends State<MetalCardHero>
    with TickerProviderStateMixin {
  late final AnimationController _float = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 7),
  )..repeat();
  late final AnimationController _sheen = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 4200),
  )..repeat();

  @override
  void dispose() {
    _float.dispose();
    _sheen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;
    final h = w / 1.586; // bank card ratio
    return Semantics(
      label: 'Fareenn card',
      image: true,
      child: SizedBox(
        width: w + 40,
        height: h + 120,
        child: AnimatedBuilder(
          animation: Listenable.merge([_float, _sheen]),
          builder: (context, _) {
            final a = _float.value * 2 * math.pi;
            final bob = math.sin(a) * 7;
            final tiltY = math.sin(a) * 0.16;
            final tiltX = 0.08 + math.cos(a) * 0.05;
            final card = _MetalCard(width: w, height: h, sheen: _sheen.value);
            Widget tilted(Widget child) => Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0012)
                ..rotateX(tiltX)
                ..rotateY(tiltY)
                ..rotateZ(-0.03),
              child: child,
            );
            return Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.topCenter,
              children: [
                // Water: ripples and a soft reflection under the card.
                Positioned(
                  top: h + 14,
                  left: 0,
                  right: 0,
                  height: 100,
                  child: CustomPaint(
                    painter: _RipplePainter(_float.value, bob),
                  ),
                ),
                Positioned(
                  top: h + 26 - bob * 0.4,
                  child: Opacity(
                    opacity: 0.22,
                    child: ShaderMask(
                      shaderCallback: (r) => const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.white, Colors.transparent],
                        stops: [0, 0.45],
                      ).createShader(r),
                      blendMode: BlendMode.dstIn,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.diagonal3Values(1.0, -1.0, 1.0),
                        child: tilted(card),
                      ),
                    ),
                  ),
                ),
                // Shadow on the water.
                Positioned(
                  top: h + 10,
                  child: Container(
                    width: w * (0.78 - bob / 120),
                    height: 18,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(40),
                      boxShadow: const [
                        BoxShadow(color: Color(0x66000000), blurRadius: 24, spreadRadius: 2),
                      ],
                    ),
                  ),
                ),
                Positioned(top: 8 + bob, child: tilted(card)),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _MetalCard extends StatelessWidget {
  final double width;
  final double height;
  final double sheen;
  const _MetalCard({required this.width, required this.height, required this.sheen});

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(width * 0.055);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: const [
          BoxShadow(color: Color(0x80000000), blurRadius: 30, offset: Offset(0, 18)),
        ],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: CustomPaint(
          painter: _MetalPainter(sheen),
          child: Padding(
            padding: EdgeInsets.all(width * 0.065),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Image.asset(
                      'assets/images/fareenn_wordmark_plain.png',
                      height: width * 0.075,
                      filterQuality: FilterQuality.high,
                    ),
                    const Spacer(),
                    Icon(Icons.contactless_rounded, color: Colors.white70, size: width * 0.085),
                  ],
                ),
                const Spacer(),
                _Chip(size: width * 0.13),
                const Spacer(),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'DIAMOND',
                      style: TextStyle(
                        color: Colors.white.withAlpha(215),
                        fontSize: width * 0.042,
                        fontWeight: FontWeight.w700,
                        letterSpacing: width * 0.012,
                      ),
                    ),
                    const Spacer(),
                    Image.asset('assets/images/mastercard.png', height: width * 0.1),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A brushed silver EMV chip.
class _Chip extends StatelessWidget {
  final double size;
  const _Chip({required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size * 0.78,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.16),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF3F3F6), Color(0xFF9C9CA6), Color(0xFFE2E2E8), Color(0xFF7E7E88)],
        ),
      ),
      child: CustomPaint(painter: _ChipLines()),
    );
  }
}

class _ChipLines extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = const Color(0x55000000)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(0, s.height * 0.35), Offset(s.width, s.height * 0.35), p);
    canvas.drawLine(Offset(0, s.height * 0.65), Offset(s.width, s.height * 0.65), p);
    canvas.drawLine(Offset(s.width * 0.38, 0), Offset(s.width * 0.38, s.height), p);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(s.width * 0.38, s.height * 0.35, s.width * 0.3, s.height * 0.3),
        const Radius.circular(2),
      ),
      p,
    );
  }

  @override
  bool shouldRepaint(_ChipLines old) => false;
}

class _MetalPainter extends CustomPainter {
  final double sheen;
  _MetalPainter(this.sheen);

  @override
  void paint(Canvas canvas, Size s) {
    final rect = Offset.zero & s;
    // Graphite metal base.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF1C1C21),
            Color(0xFF5A5A63),
            Color(0xFF26262C),
            Color(0xFF8A8A94),
            Color(0xFF1E1E23),
          ],
          stops: [0, 0.3, 0.52, 0.74, 1],
        ).createShader(rect),
    );

    // Brushed grain.
    final grain = Paint()..strokeWidth = 0.6;
    final rnd = math.Random(7);
    for (double y = 0; y < s.height; y += 1.6) {
      grain.color = Colors.white.withAlpha(4 + rnd.nextInt(9));
      canvas.drawLine(Offset(0, y), Offset(s.width, y), grain);
    }

    // Diamond facets: a lattice of rhombi, lit and shaded alternately.
    final d = s.width / 7;
    final facet = Paint();
    for (var row = -1; row < s.height / (d / 2) + 2; row++) {
      for (var col = -1; col < s.width / d + 2; col++) {
        final cx = col * d + (row.isOdd ? d / 2 : 0);
        final cy = row * d / 2;
        final path = Path()
          ..moveTo(cx, cy - d / 2)
          ..lineTo(cx + d / 2, cy)
          ..lineTo(cx, cy + d / 2)
          ..lineTo(cx - d / 2, cy)
          ..close();
        // Top half lit, bottom half shaded, like a cut stone.
        final top = Path()
          ..moveTo(cx - d / 2, cy)
          ..lineTo(cx, cy - d / 2)
          ..lineTo(cx + d / 2, cy)
          ..close();
        facet.color = Colors.white.withAlpha((row + col).isEven ? 14 : 7);
        canvas.drawPath(top, facet);
        facet.color = Colors.black.withAlpha((row + col).isEven ? 20 : 30);
        canvas.drawPath(
          Path()
            ..moveTo(cx - d / 2, cy)
            ..lineTo(cx, cy + d / 2)
            ..lineTo(cx + d / 2, cy)
            ..close(),
          facet,
        );
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.5
            ..color = Colors.white.withAlpha(16),
        );
      }
    }

    // Light sweeping across the metal.
    final x = -0.6 + sheen * 2.2;
    canvas.drawRect(
      rect,
      Paint()
        ..blendMode = BlendMode.plus
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: const [
            Color(0x00FFFFFF),
            Color(0x38FFFFFF),
            Color(0x70FFFFFF),
            Color(0x38FFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: [
            (x - 0.18).clamp(0.0, 1.0),
            (x - 0.06).clamp(0.0, 1.0),
            x.clamp(0.0, 1.0),
            (x + 0.06).clamp(0.0, 1.0),
            (x + 0.18).clamp(0.0, 1.0),
          ],
        ).createShader(rect),
    );

    // Polished bevel.
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.75), Radius.circular(s.width * 0.055)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xCCFFFFFF), Color(0x22FFFFFF), Color(0x88FFFFFF)],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_MetalPainter old) => old.sheen != sheen;
}

/// Rings spreading on the water under the card.
class _RipplePainter extends CustomPainter {
  final double t;
  final double bob;
  _RipplePainter(this.t, this.bob);

  @override
  void paint(Canvas canvas, Size s) {
    final c = Offset(s.width / 2, 8);
    for (var i = 0; i < 4; i++) {
      final p = (t * 2 + i / 4) % 1.0;
      final rx = s.width * (0.28 + p * 0.55);
      final ry = rx * 0.13;
      canvas.drawOval(
        Rect.fromCenter(center: c, width: rx * 2, height: ry * 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 * (1 - p) + 0.4
          ..color = Colors.white.withAlpha((110 * (1 - p)).round()),
      );
    }
    // Gentle surface sheen.
    canvas.drawOval(
      Rect.fromCenter(center: c, width: s.width * 0.9, height: 26 + bob),
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x26FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Rect.fromCenter(center: c, width: s.width * 0.9, height: 40)),
    );
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.t != t || old.bob != bob;
}
