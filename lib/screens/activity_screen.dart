import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../models/activity_item.dart';
import '../state/kash_app_state.dart';
import '../widgets/activity_tile.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/touch_scale.dart';

/// All of the customer's transactions, grouped by day, with quick filters.
class ActivityScreen extends StatefulWidget {
  const ActivityScreen({super.key});

  @override
  State<ActivityScreen> createState() => _ActivityScreenState();
}

class _ActivityScreenState extends State<ActivityScreen> {
  String _filter = 'All';
  static const _filters = ['All', 'Money in', 'Money out', 'Pending'];

  bool _keep(ActivityItem i) => switch (_filter) {
    'Money in' => i.isIn,
    'Money out' => i.isOut,
    'Pending' => i.isPending,
    _ => true,
  };

  String _dayLabel(DateTime t) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    if (day == today) return 'Today';
    if (day == today.subtract(const Duration(days: 1))) return 'Yesterday';
    return DateFormat(day.year == now.year ? 'EEEE, d MMMM' : 'd MMMM yyyy').format(t);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<KashAppState>();
    final items = state.activity.where(_keep).toList();
    final children = <Widget>[];
    String? lastDay;
    for (final i in items) {
      final day = _dayLabel(i.at);
      if (day != lastDay) {
        children.add(
          Padding(
            padding: EdgeInsets.only(top: lastDay == null ? 4 : 18, bottom: 8),
            child: Text(
              day,
              style: const TextStyle(
                color: BybitPalette.muted,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        );
        lastDay = day;
      }
      children
        ..add(ActivityTile(item: i))
        ..add(const SizedBox(height: 8));
    }

    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Transactions'),
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _filters.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, n) {
                  final f = _filters[n];
                  final on = f == _filter;
                  return Center(
                    child: TouchScale(
                      onTap: () => setState(() => _filter = f),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: on ? Colors.white : BybitPalette.surface,
                          borderRadius: BorderRadius.circular(100),
                        ),
                        child: Text(
                          f,
                          style: TextStyle(
                            color: on ? Colors.black : Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                color: BybitPalette.accent,
                onRefresh: state.syncFromBackend,
                child: items.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          const SizedBox(height: 120),
                          Center(
                            child: Text(
                              state.activity.isEmpty
                                  ? 'No transactions yet'
                                  : 'Nothing here',
                              style: const TextStyle(
                                color: BybitPalette.muted,
                                fontSize: 14,
                              ),
                            ),
                          ),
                        ],
                      )
                    : ListView(
                        physics: const AlwaysScrollableScrollPhysics(
                          parent: BouncingScrollPhysics(),
                        ),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                        children: children,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
