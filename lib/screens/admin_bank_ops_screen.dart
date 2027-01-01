import 'dart:convert';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import '../widgets/polish.dart';
import 'digital_banking_screens.dart' show showProofImage, usd, subGradient, categoryIcon;

const _gold = Color(0xFFFFC857);
const _teal = Color(0xFF20C997);

Widget _chip(String label, Color color) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
  decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(100)),
  child: Text(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800)),
);

Widget _filters(List<(String, String)> options, String selected, ValueChanged<String> onPick) => SingleChildScrollView(
  scrollDirection: Axis.horizontal,
  padding: const EdgeInsets.symmetric(horizontal: 16),
  child: Row(
    children: [
      for (final (v, l) in options)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: ChoiceChip(
            label: Text(l),
            selected: v == selected,
            onSelected: (_) => onPick(v),
            showCheckmark: false,
            selectedColor: BybitPalette.accent,
            backgroundColor: BybitPalette.surface2,
            side: BorderSide.none,
            labelStyle: TextStyle(color: v == selected ? Colors.white : BybitPalette.muted, fontWeight: FontWeight.w800),
          ),
        ),
    ],
  ),
);

String _date(String? iso) {
  if (iso == null || iso.length < 10) return '—';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final d = DateTime.parse(iso);
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

// ── Prepaid bills ─────────────────────────────────────────────────────────

/// Admin: prepaid monthly bills. Pay each month when it falls due and
/// upload the payment proof; the customer sees it in their app.
class AdminBankBillsScreen extends StatefulWidget {
  const AdminBankBillsScreen({super.key});

  @override
  State<AdminBankBillsScreen> createState() => _AdminBankBillsScreenState();
}

class _AdminBankBillsScreenState extends State<AdminBankBillsScreen> {
  String _filter = 'DUE';
  List<Map<String, dynamic>>? _bills;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.adminBankBills(status: _filter);
      if (mounted) setState(() => _bills = (r['bills'] as List).cast<Map<String, dynamic>>());
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bills = _bills;
    final today = DateTime.now().toIso8601String().substring(0, 10);
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Prepaid bills'),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 8),
            _filters(
              const [('DUE', 'Due this week'), ('ACTIVE', 'Active'), ('DONE', 'All paid'), ('CANCELLED', 'Cancelled'), ('ALL', 'All')],
              _filter,
              (v) {
                setState(() {
                  _filter = v;
                  _bills = null;
                });
                _load();
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child:
                  bills == null
                      ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                      : bills.isEmpty
                      ? const Center(child: Text('Nothing here', style: TextStyle(color: BybitPalette.muted)))
                      : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                          itemCount: bills.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (_, i) {
                            final b = bills[i];
                            final next = b['nextDue'] as String?;
                            final late = next != null && next.compareTo(today) < 0;
                            return InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () async {
                                await Navigator.of(context).push(kashRoute(_AdminBillDetail(billId: b['id'] as String)));
                                _load();
                              },
                              child: Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: BybitPalette.surface,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: late ? BybitPalette.red : BybitPalette.hairline),
                                ),
                                child: Row(
                                  children: [
                                    Icon(categoryIcon(b['category'] ?? ''), color: _gold),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('${b['title']} · ${usd(b['monthly'] as num)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                          Text(
                                            '${b['customer']?['name'] ?? ''} · ${b['methodName']} · ${b['paidMonths']}/${b['months']} paid',
                                            style: const TextStyle(color: BybitPalette.muted, fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (b['status'] == 'ACTIVE' && next != null)
                                      _chip(late ? 'Late ${_date(next)}' : 'Due ${_date(next)}', late ? BybitPalette.red : _gold)
                                    else
                                      _chip(b['status'] == 'DONE' ? 'All paid' : '${b['status']}', b['status'] == 'DONE' ? _teal : BybitPalette.muted),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AdminBillDetail extends StatefulWidget {
  final String billId;
  const _AdminBillDetail({required this.billId});

  @override
  State<_AdminBillDetail> createState() => _AdminBillDetailState();
}

class _AdminBillDetailState extends State<_AdminBillDetail> {
  Map<String, dynamic>? _b;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.adminBankBill(widget.billId);
      if (mounted) setState(() => _b = r['bill'] as Map<String, dynamic>);
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  Future<void> _pay(Map<String, dynamic> p) async {
    final b = _b!;
    XFile? image;
    final ref = TextEditingController();
    final go = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: BybitPalette.surface,
      builder:
          (ctx) => Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: StatefulBuilder(
              builder:
                  (ctx, set) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Pay ${usd(p['amount'] as num)} · ${b['title']} (month ${p['seq']})',
                        style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900),
                      ),
                      const SizedBox(height: 6),
                      SelectableText(
                        [
                          b['methodName'],
                          if (b['company'] != null) b['company'],
                          if (b['accountRef'] != null) 'Account / meter: ${b['accountRef']}',
                          if (b['payee'] != null) b['payee'],
                        ].join('\n'),
                        style: const TextStyle(color: BybitPalette.muted),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final f = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 70, maxWidth: 1600);
                          if (f != null) set(() => image = f);
                        },
                        icon: Icon(image == null ? Icons.upload_rounded : Icons.check_rounded, color: Colors.white),
                        label: Text(image == null ? 'Upload payment proof' : 'Proof: ${image!.name}', style: const TextStyle(color: Colors.white)),
                      ),
                      TextField(
                        controller: ref,
                        style: const TextStyle(color: Colors.white),
                        decoration: const InputDecoration(labelText: 'Transaction reference (optional)', labelStyle: TextStyle(color: BybitPalette.muted)),
                      ),
                      const SizedBox(height: 16),
                      BybitPrimaryButton(label: 'Mark paid', enabled: image != null, onTap: () => Navigator.of(ctx).pop(true)),
                    ],
                  ),
            ),
          ),
    );
    if (go != true || image == null) return;
    final name = image!.name.toLowerCase();
    final type = name.endsWith('.png') ? 'png' : name.endsWith('.webp') ? 'webp' : 'jpeg';
    final proof = 'data:image/$type;base64,${base64Encode(await image!.readAsBytes())}';
    setState(() => _busy = true);
    try {
      final r = await ApiService.adminBankPayBillMonth(widget.billId, p['id'] as String, proofImage: proof, reference: ref.text.trim());
      if (!mounted) return;
      setState(() => _b = r['bill'] as Map<String, dynamic>);
      BybitToast.show(context, 'Month ${p['seq']} marked paid', type: BybitToastType.success);
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _proof(Map<String, dynamic> p) async {
    try {
      final r = await ApiService.bankBillProof(widget.billId, p['id'] as String, admin: true);
      if (mounted) await showProofImage(context, r['image'] as String, reference: r['reference'] as String?);
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _b;
    final payments = ((b?['payments'] as List?) ?? []).cast<Map<String, dynamic>>();
    final firstPending = payments.where((p) => p['status'] == 'PENDING').firstOrNull;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Prepaid bill'),
      body: SafeArea(
        child:
            b == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(16)),
                      child: SelectableText(
                        [
                          '${b['title']} · ${usd(b['monthly'] as num)} a month × ${b['months']}',
                          'Customer: ${b['customer']?['name']} (Wallet ID ${b['customer']?['walletId']})',
                          'Pay by: ${b['methodName']}${b['payee'] != null ? ' · ${b['payee']}' : ''}',
                          if (b['company'] != null) 'Company: ${b['company']}',
                          if (b['accountRef'] != null) 'Account / meter: ${b['accountRef']}',
                          'Status: ${b['status']}',
                        ].join('\n'),
                        style: const TextStyle(color: Colors.white, height: 1.5),
                      ),
                    ),
                    const SizedBox(height: 16),
                    for (final p in payments)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(14)),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Month ${p['seq']} · ${usd(p['amount'] as num)}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                  Text('Due ${_date(p['dueDate'] as String?)}', style: const TextStyle(color: BybitPalette.muted, fontSize: 12)),
                                ],
                              ),
                            ),
                            if (p['status'] == 'PAID') ...[
                              if (p['hasProof'] == true) TextButton(onPressed: () => _proof(p), child: const Text('Proof')),
                              _chip('Paid', _teal),
                            ] else if (p['status'] == 'REFUNDED')
                              _chip('Refunded', BybitPalette.muted)
                            else if (b['status'] == 'ACTIVE' && identical(p, firstPending))
                              TextButton(onPressed: _busy ? null : () => _pay(p), child: const Text('Pay'))
                            else
                              _chip('Waiting', _gold),
                          ],
                        ),
                      ),
                  ],
                ),
      ),
    );
  }
}

// ── Card orders ───────────────────────────────────────────────────────────

/// Admin: card orders for sub-accounts. Issue (optionally with the last 4
/// digits) or decline with a reason; the customer is notified either way.
class AdminBankCardsScreen extends StatefulWidget {
  const AdminBankCardsScreen({super.key});

  @override
  State<AdminBankCardsScreen> createState() => _AdminBankCardsScreenState();
}

class _AdminBankCardsScreenState extends State<AdminBankCardsScreen> {
  String _filter = 'REQUESTED';
  List<Map<String, dynamic>>? _cards;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.adminBankCards(status: _filter);
      if (mounted) setState(() => _cards = (r['cards'] as List).cast<Map<String, dynamic>>());
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  Future<void> _decide(Map<String, dynamic> c, bool issue) async {
    final a = TextEditingController();
    final b = TextEditingController();
    final go = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: BybitPalette.surface,
      builder:
          (ctx) => Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(issue ? 'Issue ${c['type'] == 'PHYSICAL' ? 'physical' : 'virtual'} card' : 'Decline card request',
                    style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
                const SizedBox(height: 10),
                if (issue)
                  TextField(
                    controller: a,
                    maxLength: 4,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(labelText: 'Last 4 digits (optional)', labelStyle: TextStyle(color: BybitPalette.muted)),
                  ),
                TextField(
                  controller: b,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: issue ? 'Note for the customer (e.g. courier)' : 'Reason',
                    labelStyle: const TextStyle(color: BybitPalette.muted),
                  ),
                ),
                const SizedBox(height: 16),
                BybitPrimaryButton(label: issue ? 'Issue card' : 'Decline', onTap: () => Navigator.of(ctx).pop(true)),
              ],
            ),
          ),
    );
    if (go != true) return;
    try {
      if (issue) {
        await ApiService.adminBankIssueCard(c['id'] as String, last4: a.text.trim(), note: b.text.trim());
      } else {
        await ApiService.adminBankRejectCard(c['id'] as String, b.text.trim());
      }
      if (!mounted) return;
      BybitToast.show(context, issue ? 'Card issued' : 'Request declined', type: BybitToastType.success);
      _load();
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cards = _cards;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Card orders'),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 8),
            _filters(
              const [('REQUESTED', 'New'), ('ISSUED', 'Issued'), ('REJECTED', 'Declined'), ('ALL', 'All')],
              _filter,
              (v) {
                setState(() {
                  _filter = v;
                  _cards = null;
                });
                _load();
              },
            ),
            const SizedBox(height: 8),
            Expanded(
              child:
                  cards == null
                      ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                      : cards.isEmpty
                      ? const Center(child: Text('Nothing here', style: TextStyle(color: BybitPalette.muted)))
                      : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                          itemCount: cards.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (_, i) {
                            final c = cards[i];
                            final sub = c['subaccount'] as Map<String, dynamic>? ?? {};
                            final physical = c['type'] == 'PHYSICAL';
                            return Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(16)),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        width: 48,
                                        height: 32,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(colors: subGradient(sub['color'])),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          '${physical ? 'Physical' : 'Virtual'} · ${c['nameOnCard']}',
                                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                                        ),
                                      ),
                                      _chip(
                                        '${c['status']}',
                                        switch (c['status']) { 'REQUESTED' => _gold, 'ISSUED' => _teal, _ => BybitPalette.muted },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  SelectableText(
                                    [
                                      'Customer: ${c['customer']?['name']} (Wallet ID ${c['customer']?['walletId']})',
                                      'Sub-account: ${sub['name']} · ${usd((sub['balance'] as num?) ?? 0)}',
                                      if (physical) 'Deliver to: ${c['address']}, ${c['city']} · ${c['phone']}',
                                      'Ordered ${_date(c['createdAt'] as String?)}',
                                      if (c['last4'] != null) 'Card ending ${c['last4']}',
                                      if (c['note'] != null) 'Note: ${c['note']}',
                                    ].join('\n'),
                                    style: const TextStyle(color: BybitPalette.muted, height: 1.45, fontSize: 12.5),
                                  ),
                                  if (c['status'] == 'REQUESTED') ...[
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        TextButton(onPressed: () => _decide(c, false), child: const Text('Decline', style: TextStyle(color: BybitPalette.muted))),
                                        const Spacer(),
                                        FilledButton(
                                          style: FilledButton.styleFrom(backgroundColor: BybitPalette.accent),
                                          onPressed: () => _decide(c, true),
                                          child: const Text('Issue card'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ),
            ),
          ],
        ),
      ),
    );
  }
}
