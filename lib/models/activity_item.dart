/// One line of the customer's own activity (GET /wallet/activity): a real
/// transaction in the currency it happened in.
class ActivityItem {
  final String id;
  final String kind; // topup, transfer, payment, mobile_send, mobile_deposit, convert, other
  final String direction; // in, out, convert
  final String title;
  final String subtitle;
  final double amount;
  final String currency;
  final double? fee;
  final String status; // Completed, On hold, Processing, Paid, Refunded, Reversed
  final String? note;
  final DateTime at;
  final DateTime? paidAt;

  const ActivityItem({
    required this.id,
    required this.kind,
    required this.direction,
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.currency,
    required this.status,
    required this.at,
    this.fee,
    this.note,
    this.paidAt,
  });

  bool get isIn => direction == 'in';
  bool get isOut => direction == 'out';
  bool get isPending => status == 'On hold' || status == 'Processing';
  bool get isUndone => status == 'Refunded' || status == 'Reversed';

  static double _n(dynamic v) => double.tryParse(v?.toString() ?? '') ?? 0;

  factory ActivityItem.fromJson(Map<String, dynamic> j) => ActivityItem(
    id: j['id']?.toString() ?? '',
    kind: j['kind'] as String? ?? 'other',
    direction: j['direction'] as String? ?? 'out',
    title: j['title'] as String? ?? '',
    subtitle: j['subtitle'] as String? ?? '',
    amount: _n(j['amount']),
    currency: j['currency'] as String? ?? 'USD',
    fee: j['fee'] == null ? null : _n(j['fee']),
    status: j['status'] as String? ?? 'Completed',
    note: j['note'] as String?,
    at: DateTime.tryParse(j['at']?.toString() ?? '')?.toLocal() ?? DateTime.now(),
    paidAt: DateTime.tryParse(j['paidAt']?.toString() ?? '')?.toLocal(),
  );
}
