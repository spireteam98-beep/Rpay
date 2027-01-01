import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/touch_scale.dart';

/// Admin: customers' Waafi / M-Pesa sends that Fareenn pays by hand.
///
/// The money is already held from the customer's wallet. Pay the recipient
/// (Waafi / M-Pesa), then "Mark as paid" with the payment message or a
/// screenshot — the customer is notified. "Cancel & refund" puts the money
/// back in the wallet it came from.
class AdminPayoutsScreen extends StatefulWidget {
  const AdminPayoutsScreen({super.key});

  @override
  State<AdminPayoutsScreen> createState() => _AdminPayoutsScreenState();
}

class _AdminPayoutsScreenState extends State<AdminPayoutsScreen> {
  static const _tabs = [
    ('PENDING_PAYOUT', 'To pay'),
    ('PAID', 'Paid'),
    ('CANCELLED', 'Cancelled'),
  ];
  String _status = 'PENDING_PAYOUT';
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _outstanding = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final body = await ApiService.adminPayouts(status: _status);
      if (!mounted) return;
      setState(() {
        _items = List<Map<String, dynamic>>.from(body['payouts'] as List);
        _outstanding = List<Map<String, dynamic>>.from(
          body['outstanding'] as List? ?? [],
        );
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load payouts');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static double _n(dynamic v) => double.tryParse(v?.toString() ?? '') ?? 0;
  static String _money(dynamic v, String? c) =>
      '${c ?? 'KES'} ${NumberFormat('#,##0.00').format(_n(v))}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Outstanding payouts'),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Row(
                children:
                    _tabs.map((t) {
                      final selected = t.$1 == _status;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: TouchScale(
                            onTap: () {
                              if (selected) return;
                              setState(() => _status = t.$1);
                              _load();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color:
                                    selected
                                        ? BybitPalette.accent
                                        : BybitPalette.surface,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                t.$2,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
              ),
            ),
            if (_status == 'PENDING_PAYOUT' && _outstanding.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: BybitPalette.surface,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    'Outstanding: ${_outstanding.map((o) => '${_money(o['amount'], o['currency'] as String?)} (${o['count']})').join('  ·  ')}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: BybitPalette.accent),
      );
    }
    if (_error != null) {
      return Center(
        child: Text(_error!, style: const TextStyle(color: BybitPalette.muted)),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: Text(
          _status == 'PENDING_PAYOUT' ? 'Nothing to pay right now' : 'None yet',
          style: const TextStyle(color: BybitPalette.muted),
        ),
      );
    }
    return RefreshIndicator(
      color: BybitPalette.accent,
      onRefresh: _load,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: _items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) => _card(_items[i]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> p) {
    final payout = _money(
      p['payout_amount'] ?? p['amount_kes'],
      p['payout_currency'] as String?,
    );
    final from =
        p['source_amount'] != null
            ? _money(p['source_amount'], p['source_currency'] as String?)
            : null;
    final created = DateTime.tryParse(p['created_at']?.toString() ?? '');
    final phone = p['phone']?.toString() ?? '';
    final walletId = p['wallet_number']?.toString();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: BybitPalette.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: BybitPalette.surface2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  p['rail']?.toString() ?? '',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const Spacer(),
              if (created != null)
                Text(
                  DateFormat('d MMM, HH:mm').format(created.toLocal()),
                  style: const TextStyle(
                    color: BybitPalette.muted,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            payout,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          TouchScale(
            onTap: () {
              Clipboard.setData(ClipboardData(text: phone));
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('$phone copied')));
            },
            child: Row(
              children: [
                Text(
                  'Pay to $phone',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(
                  Icons.copy_rounded,
                  size: 14,
                  color: BybitPalette.muted2,
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'From ${p['full_name'] ?? ''}${walletId == null ? '' : ' · Wallet ID $walletId'}${from == null ? '' : ' · sent $from'}',
            style: const TextStyle(color: BybitPalette.muted2, fontSize: 12.5),
          ),
          if ((p['admin_note'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Note: ${p['admin_note']}',
              style: const TextStyle(color: BybitPalette.muted2, fontSize: 12.5),
            ),
          ],
          if (p['has_proof'] == true) ...[
            const SizedBox(height: 8),
            TouchScale(
              onTap: () => _showProof(p['id'].toString()),
              child: const Text(
                'View payment screenshot',
                style: TextStyle(
                  color: BybitPalette.accentSoft,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
          if (_status == 'PENDING_PAYOUT') ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _cancel(p),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: BybitPalette.hairline),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text('Cancel & refund'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () => _markPaid(p),
                    style: FilledButton.styleFrom(
                      backgroundColor: BybitPalette.accent,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'Mark as paid',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  void _showProof(String id) {
    showDialog<void>(
      context: context,
      builder:
          (_) => Dialog(
            backgroundColor: BybitPalette.surface,
            child: InteractiveViewer(
              child: Image.network(
                ApiService.adminPayoutProofUrl(id),
                headers: ApiService.authHeaders,
                errorBuilder:
                    (_, __, ___) => const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'Could not load the screenshot',
                        style: TextStyle(color: BybitPalette.muted),
                      ),
                    ),
              ),
            ),
          ),
    );
  }

  Future<void> _markPaid(Map<String, dynamic> p) async {
    final done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _MarkPaidSheet(payout: p),
    );
    if (done == true) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Marked as paid. The customer was notified.')),
      );
      _load();
    }
  }

  Future<void> _cancel(Map<String, dynamic> p) async {
    final note = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            backgroundColor: BybitPalette.surface,
            title: const Text(
              'Cancel and refund?',
              style: TextStyle(color: Colors.white),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'The money goes back to ${p['full_name'] ?? 'the customer'}\'s wallet and they are told why.',
                  style: const TextStyle(color: BybitPalette.muted2),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: note,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'Reason, e.g. number not registered',
                    hintStyle: TextStyle(color: BybitPalette.muted),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Keep'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text(
                  'Cancel & refund',
                  style: TextStyle(color: BybitPalette.red),
                ),
              ),
            ],
          ),
    );
    if (ok != true) return;
    try {
      await ApiService.adminCancelPayout(p['id'].toString(), note: note.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cancelled and refunded.')),
      );
      _load();
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}

/// Payment reference and/or screenshot, then confirm.
class _MarkPaidSheet extends StatefulWidget {
  final Map<String, dynamic> payout;
  const _MarkPaidSheet({required this.payout});

  @override
  State<_MarkPaidSheet> createState() => _MarkPaidSheetState();
}

class _MarkPaidSheetState extends State<_MarkPaidSheet> {
  final _note = TextEditingController();
  XFile? _image;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final file = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 70,
      maxWidth: 1600,
    );
    if (file != null && mounted) setState(() => _image = file);
  }

  Future<void> _save() async {
    if (_note.text.trim().isEmpty && _image == null) {
      setState(() => _error = 'Add the payment message/reference or a screenshot');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      String? base64;
      String? type;
      if (_image != null) {
        base64 = base64Encode(await _image!.readAsBytes());
        final name = _image!.name.toLowerCase();
        type =
            name.endsWith('.png')
                ? 'image/png'
                : name.endsWith('.webp')
                ? 'image/webp'
                : 'image/jpeg';
      }
      await ApiService.adminMarkPayoutPaid(
        widget.payout['id'].toString(),
        note: _note.text.trim(),
        proofBase64: base64,
        proofContentType: type,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save. Try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.payout;
    final amount =
        '${p['payout_currency'] ?? 'KES'} ${NumberFormat('#,##0.00').format(double.tryParse((p['payout_amount'] ?? p['amount_kes']).toString()) ?? 0)}';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
        decoration: const BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Paid $amount to ${p['phone']}?',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Paste the Waafi / M-Pesa confirmation message or its reference, and/or attach a screenshot. The customer sees the reference in their notification.',
                style: TextStyle(color: BybitPalette.muted2, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _note,
                maxLines: 3,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: BybitPalette.input,
                  hintText: 'e.g. EVC ref 8823 1145',
                  hintStyle: const TextStyle(color: BybitPalette.muted),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TouchScale(
                onTap: _saving ? null : _pick,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: BybitPalette.surface2,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _image == null
                            ? Icons.add_photo_alternate_outlined
                            : Icons.check_circle_rounded,
                        color:
                            _image == null
                                ? BybitPalette.muted2
                                : BybitPalette.green,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _image == null
                              ? 'Attach payment screenshot'
                              : _image!.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(color: BybitPalette.red, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 16),
              BybitPrimaryButton(
                label: _saving ? 'Saving…' : 'Confirm paid',
                enabled: !_saving,
                onTap: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
