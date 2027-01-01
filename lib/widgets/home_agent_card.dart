import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../screens/agent_screen.dart';
import '../state/kash_app_state.dart';
import 'bybit_wallet_ui.dart';
import 'kash_widgets.dart';
import 'touch_scale.dart';

/// Home entry to the agent programme: "Become an agent" for customers,
/// "Application under review" while pending, "Agent dashboard" once active.
class HomeAgentCard extends StatelessWidget {
  const HomeAgentCard({super.key});

  @override
  Widget build(BuildContext context) {
    final status = context.select<KashAppState, String?>(
      (s) => s.myAgentStatus,
    );
    final (
      IconData icon,
      String title,
      String subtitle,
      String cta,
    ) = switch (status) {
      'ACTIVE' => (
        Icons.insights_rounded,
        'Agent dashboard',
        'Your customers, their activity and your commission',
        'Open',
      ),
      'PENDING_REVIEW' || 'PENDING' => (
        Icons.hourglass_top_rounded,
        'Agent application sent',
        "We're reviewing it. You'll get a notification once approved.",
        'View',
      ),
      'SUSPENDED' || 'REJECTED' => (
        Icons.support_agent_rounded,
        'Agent account',
        'See the status of your agent account',
        'View',
      ),
      _ => (
        Icons.support_agent_rounded,
        'Become a Fareenn agent',
        'Bring customers and earn 1.5% of every top-up they make',
        'Apply',
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: TouchScale(
        onTap: () => Navigator.of(context).push(kashRoute(const AgentScreen())),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: BybitPalette.hairline),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: BybitPalette.accent.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: BybitPalette.accent, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: BybitPalette.muted,
                        fontSize: 12.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: BybitPalette.accent,
                  borderRadius: BorderRadius.circular(100),
                ),
                child: Text(
                  cta,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
