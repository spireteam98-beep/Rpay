import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import '../../constants/app_theme.dart';

class FareennBackgroundGlow extends StatelessWidget {
  final Widget child;

  const FareennBackgroundGlow({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // Background color
        Container(color: AppTheme.darkBackground),
        
        // Top right red glow
        Positioned(
          top: -150,
          right: -100,
          width: 350,
          height: 350,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.primaryColor.withValues(alpha: 0.20),
            ),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 120, sigmaY: 120),
              child: const SizedBox(),
            ),
          ),
        ),
        
        // Bottom left deep-red glow
        Positioned(
          bottom: -150,
          left: -100,
          width: 350,
          height: 350,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppTheme.limeDeep.withValues(alpha: 0.15),
            ),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 120, sigmaY: 120),
              child: const SizedBox(),
            ),
          ),
        ),

        // Foreground content
        Positioned.fill(child: child),
      ],
    );
  }
}
