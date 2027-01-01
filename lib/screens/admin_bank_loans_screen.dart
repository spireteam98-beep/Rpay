import 'dart:convert';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';
import 'digital_banking_screens.dart'
    show showProofImage, usd, loanStatusColor, loanStatusLabel, bankMethodIcon;

/// Admin: digital banking loans. Approve or reject requests, then pay each
/// planned item on its date and upload the payment proof.
class AdminBankLoansScreen extends StatefulWidget {
  const AdminBankLoansScreen({super.key});

  @override
  State<AdminBankLoansScreen> createState() => _AdminBankLoansScreenState();
}

class _AdminBankLoansScreenState extends State<AdminBankLoansScreen> {
  String _filter = 'PENDING';
  List<Map<String, dynamic>>? _loans;
  Map<String, dynamic>? _settings;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.adminBankLoans(status: _filter == 'ALL' ? null : _filter);
      if (!mounted) return;
      setState(() {
        _loans = (r['loans'] as List).cast<Map<String, dynamic>>();
        _settings = r['settings'];
      });
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  Future<void> _editSettings() async {
    final s = _settings ?? {};
    final fee = TextEditingController(text: '${s['feePercent'] ?? 10}');
    final min = TextEditingController(text: '${s['minAmount'] ?? 50}');
    final max = TextEditingController(text: '${s['maxAmount'] ?? 2000}');
    final term = TextEditingController(text: '${s['maxTermMonths'] ?? 24}');
    var enabled = s['enabled'] != false;
    final save = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: BybitPalette.surface,
      builder:
          (ctx) => Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
            child: StatefulBuilder(
              builder:
                  (ctx, set) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Loan settings', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
                      SwitchListTile(
                        title: const Text('Loans open for new requests', style: TextStyle(color: Colors.white)),
                        value: enabled,
                        activeThumbColor: BybitPalette.accent,
                        onChanged: (v) => set(() => enabled = v),
                      ),
                      for (final (c, l) in [(fee, 'Fee %'), (min, 'Smallest loan (USD)'), (max, 'Largest loan (USD)'), (term, 'Longest term (months)')])
                        TextField(
                          controller: c,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(labelText: l, labelStyle: const TextStyle(color: BybitPalette.muted)),
                        ),
                      const SizedBox(height: 8),
                      const Text('The shortest term is set automatically so the APR stays at or under 36%.', style: TextStyle(color: BybitPalette.muted, fontSize: 12)),
                      const SizedBox(height: 14),
                      BybitPrimaryButton(label: 'Save', onTap: () => Navigator.of(ctx).pop(true)),
                    ],
                  ),
            ),
          ),
    );
    if (save != true) return;
    try {
      await ApiService.adminBankSettings({
        'enabled': enabled,
        'feePercent': double.tryParse(fee.text) ?? 10,
        'minAmount': double.tryParse(min.text) ?? 50,
        'maxAmount': double.tryParse(max.text) ?? 2000,
        'maxTermMonths': int.tryParse(term.text) ?? 24,
      });
      if (mounted) BybitToast.show(context, 'Saved', type: BybitToastType.success);
      _load();
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loans = _loans;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: BybitSubHeader(
        'Loans',
        trailing: IconButton(onPressed: _editSettings, icon: const Icon(Icons.tune_rounded, color: Colors.white)),
      ),
      body: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final (v, l) in const [('PENDING', 'To approve'), ('ACTIVE', 'Active'), ('REPAID', 'Repaid'), ('ALL', 'All')])
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(l),
                        selected: _filter == v,
                        showCheckmark: false,
                        selectedColor: BybitPalette.accent,
                        backgroundColor: BybitPalette.surface2,
                        labelStyle: TextStyle(color: _filter == v ? Colors.white : BybitPalette.muted, fontWeight: FontWeight.w800),
                        onSelected: (_) {
                          setState(() {
                            _filter = v;
                            _loans = null;
                          });
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child:
                  loans == null
                      ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                      : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 30),
                          children: [
                            if (loans.isEmpty)
                              const Padding(padding: EdgeInsets.all(30), child: Center(child: Text('Nothing here.', style: TextStyle(color: BybitPalette.muted)))),
                            for (final l in loans)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: TouchScale(
                                  onTap: () async {
                                    await Navigator.of(context).push(kashRoute(_AdminLoanDetail(loanId: l['id'])));
                                    _load();
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(16)),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text('${usd(l['amount'] as num)} · ${l['customer']['name']} (${l['customer']['walletId']})', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                              const SizedBox(height: 3),
                                              Text('${l['termMonths']} months · items paid ${l['itemsPaid']}/${l['items']} · repaid ${usd(l['repaid'] as num)}', style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5)),
                                            ],
                                          ),
                                        ),
                                        Text(loanStatusLabel(l['status']), style: TextStyle(color: loanStatusColor(l['status']), fontWeight: FontWeight.w800, fontSize: 12)),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AdminLoanDetail extends StatefulWidget {
  final String loanId;
  const _AdminLoanDetail({required this.loanId});

  @override
  State<_AdminLoanDetail> createState() => _AdminLoanDetailState();
}

class _AdminLoanDetailState extends State<_AdminLoanDetail> {
  Map<String, dynamic>? _l;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ApiService.adminBankLoan(widget.loanId);
      if (mounted) setState(() => _l = r['loan']);
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    }
  }

  Future<String?> _ask(String title, String hint) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            title: Text(title, style: const TextStyle(color: Colors.white)),
            content: TextField(
              controller: c,
              autofocus: true,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(hintText: hint, hintStyle: const TextStyle(color: BybitPalette.muted)),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
              TextButton(onPressed: () => Navigator.of(ctx).pop(c.text.trim()), child: const Text('OK')),
            ],
          ),
    );
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() call, String done) async {
    setState(() => _busy = true);
    try {
      final r = await call();
      if (!mounted) return;
      BybitToast.show(context, done, type: BybitToastType.success);
      setState(() => _l = r['loan']);
    } on ApiException catch (e) {
      if (mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pay(Map<String, dynamic> item) async {
    final fareenn = item['method'] == 'FAREENN';
    XFile? image;
    final ref = TextEditingController();
    final go = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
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
                      Text('Pay ${usd(item['amount'] as num)} · ${item['title']}', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 6),
                      SelectableText(
                        [
                          item['methodName'],
                          if (item['company'] != null) item['company'],
                          if (item['place'] != null) item['place'],
                          if (item['payee'] != null) item['payee'],
                        ].join('\n'),
                        style: const TextStyle(color: BybitPalette.muted),
                      ),
                      const SizedBox(height: 12),
                      if (fareenn)
                        const Text('This credits the customer\'s USD wallet straight away.', style: TextStyle(color: Color(0xFFFFC857)))
                      else ...[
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
                      ],
                      const SizedBox(height: 16),
                      BybitPrimaryButton(
                        label: fareenn ? 'Credit wallet' : 'Mark paid',
                        enabled: fareenn || image != null,
                        onTap: () => Navigator.of(ctx).pop(true),
                      ),
                    ],
                  ),
            ),
          ),
    );
    if (go != true) return;
    String? proof;
    if (image != null) {
      final name = image!.name.toLowerCase();
      final type = name.endsWith('.png') ? 'png' : name.endsWith('.webp') ? 'webp' : 'jpeg';
      proof = 'data:image/$type;base64,${base64Encode(await image!.readAsBytes())}';
    }
    await _run(
      () => ApiService.adminBankPayItem(widget.loanId, item['id'], proofImage: proof, reference: ref.text.trim()),
      '${item['title']} marked paid',
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Loan request'),
      body: SafeArea(
        child:
            l == null
                ? const Center(child: CircularProgressIndicator(color: BybitPalette.accent))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(18)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(usd(l['amount'] as num), style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w900)),
                              const Spacer(),
                              Text(loanStatusLabel(l['status']), style: TextStyle(color: loanStatusColor(l['status']), fontWeight: FontWeight.w800)),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${l['customer']['name']} · Wallet ${l['customer']['walletId']} · verification level ${l['customer']['kycTier']}\n'
                            'Repays ${usd(l['total'] as num)} over ${l['termMonths']} months (fee ${usd(l['fee'] as num)}, APR ${l['aprPercent']}%)\n'
                            'Repaid ${usd(l['repaid'] as num)} · left ${usd(l['outstanding'] as num)}'
                            '${l['purpose'] != null ? '\nFor: ${l['purpose']}' : ''}',
                            style: const TextStyle(color: BybitPalette.muted, height: 1.5),
                          ),
                          if (l['status'] == 'PENDING') ...[
                            const SizedBox(height: 14),
                            BybitPrimaryButton(
                              label: 'Approve',
                              enabled: !_busy,
                              onTap: () async {
                                final note = await _ask('Approve loan', 'Note to the customer (optional)');
                                if (note == null) return;
                                await _run(() => ApiService.adminBankApprove(widget.loanId, note), 'Approved');
                              },
                            ),
                            Center(
                              child: TextButton(
                                onPressed:
                                    _busy
                                        ? null
                                        : () async {
                                          final why = await _ask('Reject loan', 'Reason the customer will see');
                                          if (why == null || why.isEmpty) return;
                                          await _run(() => ApiService.adminBankReject(widget.loanId, why), 'Rejected');
                                        },
                                child: const Text('Reject', style: TextStyle(color: BybitPalette.red)),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(4, 22, 4, 10),
                      child: Text('Payments to make', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900)),
                    ),
                    for (final it in (l['items'] as List).cast<Map<String, dynamic>>())
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: BybitPalette.surface, borderRadius: BorderRadius.circular(16)),
                        child: Row(
                          children: [
                            Icon(it['status'] == 'PAID' ? Icons.check_circle_rounded : bankMethodIcon(it['method']), color: it['status'] == 'PAID' ? const Color(0xFF20C997) : Colors.white),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${usd(it['amount'] as num)} · ${it['title']}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                                  SelectableText(
                                    [it['date'], it['methodName'], if (it['company'] != null) it['company'], if (it['payee'] != null) it['payee']].join(' · '),
                                    style: const TextStyle(color: BybitPalette.muted, fontSize: 12.5),
                                  ),
                                ],
                              ),
                            ),
                            if (it['status'] == 'PAID' && it['hasProof'] == true)
                              TextButton(
                                onPressed: () async {
                                  try {
                                    final p = await ApiService.bankItemProof(widget.loanId, it['id'], admin: true);
                                    if (context.mounted) await showProofImage(context, p['proofImage'], reference: p['reference']);
                                  } on ApiException catch (e) {
                                    if (context.mounted) BybitToast.show(context, e.message, type: BybitToastType.error);
                                  }
                                },
                                child: const Text('Proof'),
                              )
                            else if (it['status'] != 'PAID' && l['status'] == 'ACTIVE')
                              TextButton(onPressed: _busy ? null : () => _pay(it), child: const Text('Pay'))
                            else if (it['status'] == 'PAID')
                              const Text('Paid', style: TextStyle(color: Color(0xFF20C997), fontWeight: FontWeight.w800)),
                          ],
                        ),
                      ),
                  ],
                ),
      ),
    );
  }
}
