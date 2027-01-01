import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/activity_item.dart';
import 'bybit_wallet_ui.dart';
import 'touch_scale.dart';

const _green = Color(0xFF20C997);
const _amber = Color(0xFFF5A623);

String formatMoney(double v, String currency) =>
    '$currency ${NumberFormat('#,##0.00').format(v)}';

String formatWhen(DateTime t) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final time = DateFormat('H:mm').format(t);
  if (day == today) return 'Today, $time';
  if (day == today.subtract(const Duration(days: 1))) return 'Yesterday, $time';
  return DateFormat('d MMM, H:mm').format(t);
}

IconData _icon(ActivityItem i) => switch (i.kind) {
  'topup' => Icons.add_rounded,
  'referral' => Icons.card_giftcard_rounded,
  'stablecoin' => Icons.currency_exchange_rounded,
  'convert' => Icons.swap_horiz_rounded,
  'payment' => Icons.storefront_rounded,
  'mobile_send' => Icons.phone_iphone_rounded,
  'mobile_deposit' => Icons.phone_iphone_rounded,
  _ => i.isIn ? Icons.south_west_rounded : Icons.north_east_rounded,
};

Color _tint(ActivityItem i) {
  if (i.isPending) return _amber;
  if (i.isIn) return _green;
  if (i.direction == 'convert') return Colors.white;
  return BybitPalette.accentIcon;
}

String _signed(ActivityItem i) {
  final money = formatMoney(i.amount, i.currency);
  if (i.isIn) return '+$money';
  if (i.isOut) return '-$money';
  return money;
}

/// One transaction row: icon, who/what, when, amount and status.
class ActivityTile extends StatelessWidget {
  final ActivityItem item;
  const ActivityTile({super.key, required this.item});

  @override
  Widget build(BuildContext context) {
    final i = item;
    final tint = _tint(i);
    final statusText = i.status == 'Completed' ? null : i.status;
    return TouchScale(
      onTap: () => showActivityDetails(context, i),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(_icon(i), color: tint, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    i.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    formatWhen(i.at),
                    style: const TextStyle(
                      color: BybitPalette.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  _signed(i),
                  style: TextStyle(
                    color:
                        i.isUndone
                            ? BybitPalette.muted
                            : i.isIn
                            ? _green
                            : Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    decoration: i.isUndone ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (statusText != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    statusText,
                    style: TextStyle(
                      color: i.isPending ? _amber : BybitPalette.muted2,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet with the whole story of one transaction.
Future<void> showActivityDetails(BuildContext context, ActivityItem i) {
  Widget row(String l, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            l,
            style: const TextStyle(color: BybitPalette.muted, fontSize: 13.5),
          ),
        ),
        Expanded(
          child: Text(
            v,
            textAlign: TextAlign.right,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
  final explain = switch (i.status) {
    'On hold' =>
      "The money is held from your balance while Fareenn sends it. You'll get a notification when it's paid.",
    'Processing' =>
      'This is being processed. We will notify you when it completes.',
    'Refunded' =>
      'This did not go through, so the money is back in your wallet.',
    'Reversed' => 'This transfer was reversed.',
    _ => null,
  };
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder:
        (_) => Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          decoration: const BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: BybitPalette.muted.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Center(
                    child: Text(
                      _signed(i),
                      style: TextStyle(
                        color: i.isIn ? _green : Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Center(
                    child: Text(
                      i.title,
                      style: const TextStyle(
                        color: BybitPalette.muted2,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  row('Status', i.status),
                  if (i.subtitle.isNotEmpty) row('Details', i.subtitle),
                  row('Date', DateFormat('d MMM yyyy, H:mm').format(i.at)),
                  if (i.paidAt != null)
                    row(
                      'Paid',
                      DateFormat('d MMM yyyy, H:mm').format(i.paidAt!),
                    ),
                  if (i.fee != null)
                    row('Fee', formatMoney(i.fee!, i.currency)),
                  if (i.note != null && i.note!.isNotEmpty)
                    row('Note', i.note!),
                  if (explain != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: BybitPalette.surface2,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        explain,
                        style: const TextStyle(
                          color: BybitPalette.muted2,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
  );
}
