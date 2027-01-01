import 'package:material_ui/material_ui.dart';
import 'kyc_review_screen.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart';
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';
import '../widgets/account_move_sheet.dart';
import '../state/kash_app_state.dart';
import 'package:provider/provider.dart';
import 'agent_fx_rate_screen.dart';
import 'agent_mobile_money_queue_screen.dart';
import 'agent_network_screen.dart';
import 'agent_p2p_queue_screen.dart';
import 'agent_usd_topup_queue_screen.dart';
import '../widgets/agent_stats_panel.dart';
import '../services/fareenn_links.dart';
import '../widgets/receive_qr_card.dart';

/// Agent hub: onboard as an agent, share a referral code that onboards new
/// customers, and assist walk-in customers with cash deposits/withdrawals —
/// earning commission on both.
class AgentScreen extends StatefulWidget {
  const AgentScreen({super.key});

  @override
  State<AgentScreen> createState() => _AgentScreenState();
}

class _AgentScreenState extends State<AgentScreen> {
  bool _loading = true;
  Map<String, dynamic>? _agent;
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _cityController = TextEditingController();
  bool _submitting = false;
  String _countryCode = 'KE';
  bool _wantsProvideKes = true;
  bool _wantsProvideUsd = false;

  static const _countries = {'KE': 'Kenya', 'SO': 'Somalia'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _cityController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final agent = await ApiService.myAgent();
    if (!mounted) return;
    setState(() {
      _agent = agent;
      _loading = false;
    });
  }

  Future<void> _register() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      BybitToast.error(context, 'Enter your business name');
      return;
    }
    if (!_wantsProvideKes && !_wantsProvideUsd) {
      BybitToast.error(context, 'Choose at least one product to offer');
      return;
    }
    setState(() => _submitting = true);
    try {
      final result = await ApiService.registerAgent(
        businessName: name,
        countryCode: _countryCode,
        phone: _phoneController.text.trim(),
        city: _cityController.text.trim(),
        wantsProvideKes: _wantsProvideKes,
        wantsProvideUsd: _wantsProvideUsd,
      );
      if (!mounted) return;
      setState(() {
        _agent = Map<String, dynamic>.from(result['agent'] as Map);
      });
      context.read<KashAppState>().markAgentApplied();
      BybitToast.success(
        context,
        'Application submitted. We will notify you once it is approved.',
      );
    } on ApiException catch (err) {
      if (!mounted) return;
      BybitToast.error(context, err.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _assist({required bool isDeposit}) async {
    final result = await showModalBottomSheet<_AssistResult>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => _AssistSheet(isDeposit: isDeposit),
    );
    if (result == null || !mounted) return;

    try {
      final response =
          isDeposit
              ? await ApiService.agentAssistedDeposit(
                customer: result.customer,
                currency: result.currency,
                amount: result.amount,
              )
              : await ApiService.agentAssistedWithdrawal(
                customer: result.customer,
                currency: result.currency,
                amount: result.amount,
              );
      if (!mounted) return;
      final customerName =
          (response[isDeposit ? 'credited' : 'debited'] as Map)['customerName']
              as String? ??
          'customer';
      BybitToast.success(
        context,
        isDeposit
            ? '${result.amount.toStringAsFixed(2)} ${result.currency} credited to $customerName'
            : '${result.amount.toStringAsFixed(2)} ${result.currency} debited from $customerName',
      );
      await _load();
      setState(() {});
    } on ApiException catch (err) {
      if (!mounted) return;
      BybitToast.error(context, err.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Agent'),
      body: SafeArea(
        child:
            _loading
                ? const Center(
                  child: CircularProgressIndicator(color: BybitPalette.accent),
                )
                : SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                  child: _agent == null ? _onboarding() : _dashboard(_agent!),
                ),
      ),
    );
  }

  Widget _onboarding() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Become an agent',
          style: TextStyle(
            color: Colors.white,
            fontSize: 28,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Onboard customers, help with cash deposits and withdrawals, and earn commission on every transaction.',
          style: TextStyle(
            color: BybitPalette.muted2,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 24),
        BybitTextField(
          label: 'Business / kiosk name',
          hint: 'e.g. Hodan Mobile Money',
          icon: Icons.storefront_rounded,
          controller: _nameController,
        ),
        const SizedBox(height: 16),
        BybitTextField(
          label: 'Phone (optional)',
          hint: '+252 61 xxx xxxx',
          icon: Icons.phone_outlined,
          controller: _phoneController,
          keyboardType: TextInputType.phone,
        ),
        const SizedBox(height: 16),
        const Text(
          'Country',
          style: TextStyle(
            color: BybitPalette.muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: BybitPalette.input,
            borderRadius: BorderRadius.circular(14),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: _countryCode,
              dropdownColor: BybitPalette.surface2,
              isExpanded: true,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
              items:
                  _countries.entries
                      .map(
                        (e) => DropdownMenuItem(
                          value: e.key,
                          child: Text(e.value),
                        ),
                      )
                      .toList(),
              onChanged:
                  (value) => setState(() => _countryCode = value ?? 'KE'),
            ),
          ),
        ),
        const SizedBox(height: 16),
        BybitTextField(
          label: 'City (optional)',
          hint: 'e.g. Nairobi',
          icon: Icons.location_city_outlined,
          controller: _cityController,
        ),
        const SizedBox(height: 20),
        const Text(
          'What will you offer?',
          style: TextStyle(
            color: BybitPalette.muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Whoever reviews your application decides which of these you\'re approved for — you can ask to change this later.',
          style: TextStyle(color: BybitPalette.muted2, fontSize: 12, height: 1.4),
        ),
        const SizedBox(height: 10),
        _ProductCheckbox(
          title: 'Provide KES',
          subtitle: 'Customers pay you USD, you send real M-Pesa/Till KES',
          value: _wantsProvideKes,
          onChanged: (v) => setState(() => _wantsProvideKes = v),
        ),
        const SizedBox(height: 10),
        _ProductCheckbox(
          title: 'Provide USD',
          subtitle: 'Customers pay you real KES, you top up their USD wallet',
          value: _wantsProvideUsd,
          onChanged: (v) => setState(() => _wantsProvideUsd = v),
        ),
        const SizedBox(height: 28),
        BybitPrimaryButton(
          label: _submitting ? 'Registering...' : 'Register as agent',
          enabled: !_submitting,
          onTap: _register,
        ),
      ],
    );
  }

  /// Agent account: cash float (USD/KES) + commission, separate from the
  /// personal wallet. Cash-ins spend float, cash-outs add to it.
  Widget _agentAccountCard(Map<String, dynamic> agent, {required double commission, required bool isActive}) {
    double n(String k) => double.tryParse(agent[k]?.toString() ?? '') ?? 0;
    final floatUsd = n('float_usd'), floatKes = n('float_kes');
    final appState = context.read<KashAppState>();
    Widget figure(String label, String value) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(color: BybitPalette.muted, fontSize: 12, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(value, style: const TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w900)),
              ),
            ],
          ),
        );

    Future<void> run(Future<void> Function() action, String done) async {
      try {
        await action();
        if (!mounted) return;
        BybitToast.show(context, done);
        await _load();
        appState.syncFromBackend();
      } on ApiException catch (e) {
        if (mounted) BybitToast.show(context, e.message);
      }
    }

    Future<void> topUp() async {
      final me = await ApiService.me();
      if (!mounted) return;
      double w(String k) => double.tryParse(me?[k]?.toString() ?? '') ?? 0;
      final pick = await showAccountMoveSheet(
        context,
        title: 'Top up agent float',
        subtitle: 'From your personal wallet to your agent float. You need float to do cash-ins.',
        available: {'USD': w('usd_balance'), 'KES': w('kes_balance')},
        actionLabel: 'Top up float',
      );
      if (pick == null) return;
      await run(() => ApiService.agentTopUp(amount: pick.amount, currency: pick.currency),
          'Float topped up: ${pick.currency} ${pick.amount.toStringAsFixed(2)}');
    }

    Future<void> toWallet() async {
      final source = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: BybitPalette.surface,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.account_balance_wallet_outlined, color: Colors.white),
                title: const Text('From float', style: TextStyle(color: Colors.white)),
                subtitle: Text('USD ${floatUsd.toStringAsFixed(2)} · KES ${floatKes.toStringAsFixed(2)}',
                    style: const TextStyle(color: BybitPalette.muted)),
                onTap: () => Navigator.pop(ctx, 'float'),
              ),
              ListTile(
                leading: const Icon(Icons.savings_outlined, color: Colors.white),
                title: const Text('From commission', style: TextStyle(color: Colors.white)),
                subtitle: Text('USD ${commission.toStringAsFixed(2)}', style: const TextStyle(color: BybitPalette.muted)),
                onTap: () => Navigator.pop(ctx, 'commission'),
              ),
            ],
          ),
        ),
      );
      if (source == null || !mounted) return;
      final fromCommission = source == 'commission';
      final pick = await showAccountMoveSheet(
        context,
        title: fromCommission ? 'Commission to wallet' : 'Float to wallet',
        subtitle: 'Moves to your personal wallet. Instant and free.',
        available: fromCommission ? {'USD': commission} : {'USD': floatUsd, 'KES': floatKes},
        actionLabel: 'Move to wallet',
      );
      if (pick == null) return;
      await run(
        () => ApiService.agentToWallet(amount: pick.amount, currency: pick.currency, fromCommission: fromCommission),
        '${pick.currency} ${pick.amount.toStringAsFixed(2)} moved to your wallet',
      );
    }

    return BybitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.account_balance_rounded, color: BybitPalette.accentIcon, size: 20),
              SizedBox(width: 8),
              Text('Agent account', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 14),
          Row(children: [
            figure('Float USD', '\$${floatUsd.toStringAsFixed(2)}'),
            figure('Float KES', 'KES ${floatKes.toStringAsFixed(2)}'),
            figure('Commission', '\$${commission.toStringAsFixed(2)}'),
          ]),
          const SizedBox(height: 8),
          const Text(
            'Separate from your personal wallet. Cash-ins use your float; cash-outs add to it.',
            style: TextStyle(color: BybitPalette.muted, fontSize: 12),
          ),
          if (isActive) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: BybitPrimaryButton(label: 'Top up float', onTap: topUp)),
                const SizedBox(width: 10),
                Expanded(
                  child: TouchScale(
                    onTap: toWallet,
                    child: Container(
                      height: 52,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        border: Border.all(color: BybitPalette.accent),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Text('Move to wallet',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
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

  Widget _dashboard(Map<String, dynamic> agent) {
    final code = agent['agent_code'] as String? ?? '';
    final balance = double.tryParse(agent['commission_balance']?.toString() ?? '') ?? 0;
    final status = agent['status'] as String? ?? 'PENDING';
    final isActive = status == 'ACTIVE';
    final canProvideKes = agent['can_provide_kes'] == true;
    final canProvideUsd = agent['can_provide_usd'] == true;
    final wantsProvideUsd = agent['wants_provide_usd'] == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                agent['business_name'] as String? ?? '',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.6,
                ),
              ),
            ),
            const SizedBox(width: 10),
            TierBadge(agent['tier'] as String?),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Share your agent code. Customers who join with it are yours, and you earn 1.5% of every top-up they make.',
          style: TextStyle(color: BybitPalette.muted2, fontSize: 14),
        ),
        if (!isActive) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: (status == 'SUSPENDED' || status == 'REJECTED'
                      ? BybitPalette.red
                      : BybitPalette.accent)
                  .withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              status == 'SUSPENDED'
                  ? 'Your agent account has been deactivated by an admin. Contact support for help.'
                  : status == 'REJECTED'
                  ? 'Your agent application was not approved. Contact support if you\'d like to reapply.'
                  : 'Your agent application is pending admin approval. Assisted deposits, withdrawals, and the M-Pesa/Till marketplace will unlock once approved.',
              style: TextStyle(
                color:
                    status == 'SUSPENDED' || status == 'REJECTED'
                        ? BybitPalette.red
                        : BybitPalette.accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
            ),
          ),
        ],
        if (isActive) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _ProductPill(label: 'Provide KES', enabled: canProvideKes),
              _ProductPill(label: 'Provide USD', enabled: canProvideUsd),
              if (wantsProvideUsd && !canProvideUsd)
                const _ProductPill(
                  label: 'USD requested — pending',
                  enabled: false,
                  pending: true,
                ),
            ],
          ),
        ],
        if (isActive) ...[
          const SizedBox(height: 20),
          // Get paid: the agent's own Wallet ID and QR.
          Builder(
            builder: (context) {
              final st = context.watch<KashAppState>();
              final id = st.walletNumber;
              if (id == null || id.isEmpty) return const SizedBox.shrink();
              return ReceiveQrCard(
                name: agent['business_name'] as String? ?? st.profileName,
                idLabel: 'Wallet ID',
                idValue: id,
                link: personPayLink(id),
                shareText:
                    'Pay ${agent['business_name'] ?? st.profileName} on Fareenn: Wallet ID $id.\n${personPayLink(id)}',
              );
            },
          ),
          const SizedBox(height: 20),
          const AgentStatsPanel(),
        ],
        const SizedBox(height: 20),
        TouchScale(
          onTap: () {
            Clipboard.setData(ClipboardData(text: code));
            BybitToast.show(context, 'Agent code copied');
          },
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            decoration: BoxDecoration(
              color: BybitPalette.accent,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Agent code',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        code,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.copy_rounded, color: Colors.white, size: 22),
              ],
            ),
          ),
        ),
        if (isActive) ...[
          const SizedBox(height: 12),
          TouchScale(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const KycReviewScreen()),
            ),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0x14FFFFFF),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0x1FFFFFFF)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.how_to_reg_outlined, color: BybitPalette.accentIcon),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Customer approvals',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: BybitPalette.muted),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        _agentAccountCard(agent, commission: balance, isActive: isActive),
        const SizedBox(height: 20),
        if (isActive)
          Row(
            children: [
              Expanded(
                child: _AssistButton(
                  icon: Icons.south_rounded,
                  label: 'Assist deposit',
                  onTap: () => _assist(isDeposit: true),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _AssistButton(
                  icon: Icons.north_rounded,
                  label: 'Assist withdrawal',
                  onTap: () => _assist(isDeposit: false),
                ),
              ),
            ],
          ),
        if (isActive) ...[
          const SizedBox(height: 12),
          TouchScale(
            onTap:
                () => Navigator.of(
                  context,
                ).push(kashRoute(const AgentP2pQueueScreen())),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              decoration: BoxDecoration(
                color: BybitPalette.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF2C2C2E)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.handshake_outlined,
                    color: BybitPalette.accent,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'P2P crypto orders to review',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: BybitPalette.muted,
                  ),
                ],
              ),
            ),
          ),
          if (canProvideKes) ...[
            const SizedBox(height: 10),
            TouchScale(
              onTap:
                  () => Navigator.of(
                    context,
                  ).push(kashRoute(const AgentMobileMoneyQueueScreen())),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                decoration: BoxDecoration(
                  color: BybitPalette.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFF2C2C2E)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.phone_iphone_rounded,
                      color: BybitPalette.accent,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'M-Pesa/Till requests to fulfill',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: BybitPalette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (canProvideUsd) ...[
            const SizedBox(height: 10),
            TouchScale(
              onTap:
                  () => Navigator.of(
                    context,
                  ).push(kashRoute(const AgentUsdTopupQueueScreen())),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
                decoration: BoxDecoration(
                  color: BybitPalette.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFF2C2C2E)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.attach_money_rounded,
                      color: BybitPalette.accent,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'USD top-up requests to review',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      color: BybitPalette.muted,
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          TouchScale(
            onTap:
                () => Navigator.of(
                  context,
                ).push(kashRoute(const AgentFxRateScreen())),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              decoration: BoxDecoration(
                color: BybitPalette.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF2C2C2E)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.currency_exchange_rounded,
                    color: BybitPalette.accent,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Set your FX rates',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: BybitPalette.muted,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          TouchScale(
            onTap:
                () => Navigator.of(
                  context,
                ).push(kashRoute(const AgentNetworkScreen())),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              decoration: BoxDecoration(
                color: BybitPalette.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF2C2C2E)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.account_tree_outlined,
                    color: BybitPalette.accent,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'My network — recruit & overrides',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const Icon(
                    Icons.chevron_right_rounded,
                    color: BybitPalette.muted,
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 28),
        const Text(
          'Recent commissions',
          style: TextStyle(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 12),
        FutureBuilder<List<dynamic>?>(
          future: ApiService.agentCommissions(),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const BybitSkeletonList(count: 3);
            }
            final commissions = snapshot.data ?? const [];
            if (commissions.isEmpty) {
              return BybitCard(
                child: const Text(
                  'No commissions yet — assist a deposit or withdrawal to start earning.',
                  style: TextStyle(color: BybitPalette.muted, fontSize: 13),
                ),
              );
            }
            return Column(
              children:
                  commissions.asMap().entries.map((entry) {
                    final index = entry.key;
                    final commission = Map<String, dynamic>.from(
                      entry.value as Map,
                    );
                    final kind = commission['kind'] as String? ?? '';
                    final relatedUser =
                        commission['related_user_name'] as String?;
                    final amount =
                        double.tryParse(commission['amount']?.toString() ?? '') ?? 0;
                    final currency = commission['currency'] as String? ?? 'USD';
                    final createdAt =
                        DateTime.tryParse(
                          commission['created_at'] as String? ?? '',
                        ) ??
                        DateTime.now();
                    return StaggeredFadeIn(
                      index: index,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: BybitCard(
                          padding: const EdgeInsets.all(15),
                          child: Row(
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                alignment: Alignment.center,
                                decoration: const BoxDecoration(
                                  color: BybitPalette.surface2,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  kind == 'deposit'
                                      ? Icons.south_rounded
                                      : kind == 'withdrawal'
                                      ? Icons.north_rounded
                                      : Icons.group_add_outlined,
                                  color: BybitPalette.accent,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      kind == 'onboarding'
                                          ? 'Customer onboarding${relatedUser != null ? ' — $relatedUser' : ''}'
                                          : '${kind[0].toUpperCase()}${kind.substring(1)}${relatedUser != null ? ' — $relatedUser' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      DateFormat(
                                        'MMM d, HH:mm',
                                      ).format(createdAt),
                                      style: const TextStyle(
                                        color: BybitPalette.muted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                '+${amount.toStringAsFixed(2)} $currency',
                                style: const TextStyle(
                                  color: BybitPalette.green,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
            );
          },
        ),
      ],
    );
  }
}

class _AssistButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _AssistButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TouchScale(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 18),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFF2C2C2E)),
        ),
        child: Column(
          children: [
            Icon(icon, color: BybitPalette.accent, size: 24),
            const SizedBox(height: 8),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssistResult {
  final String customer;
  final String currency;
  final double amount;
  const _AssistResult({
    required this.customer,
    required this.currency,
    required this.amount,
  });
}

class _AssistSheet extends StatefulWidget {
  final bool isDeposit;
  const _AssistSheet({required this.isDeposit});

  @override
  State<_AssistSheet> createState() => _AssistSheetState();
}

class _AssistSheetState extends State<_AssistSheet> {
  final _customerController = TextEditingController();
  final _amountController = TextEditingController();
  String _currency = 'KES';

  @override
  void dispose() {
    _customerController.dispose();
    _amountController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        decoration: const BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.isDeposit ? 'Assist deposit' : 'Assist withdrawal',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.isDeposit
                  ? 'Take cash from the customer, then credit their wallet.'
                  : 'Hand the customer cash, then debit their wallet.',
              style: const TextStyle(color: BybitPalette.muted2, fontSize: 13),
            ),
            const SizedBox(height: 20),
            BybitTextField(
              label: 'Customer phone or email',
              hint: '+252 61 xxx xxxx',
              icon: Icons.person_outline_rounded,
              controller: _customerController,
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: BybitTextField(
                    label: 'Amount',
                    hint: '0.00',
                    icon: Icons.payments_outlined,
                    controller: _amountController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Currency',
                        style: TextStyle(
                          color: BybitPalette.muted,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 54,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: BybitPalette.input,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _currency,
                            dropdownColor: BybitPalette.surface2,
                            isExpanded: true,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'KES',
                                child: Center(child: Text('KES')),
                              ),
                              DropdownMenuItem(
                                value: 'USD',
                                child: Center(child: Text('USD')),
                              ),
                            ],
                            onChanged:
                                (value) =>
                                    setState(() => _currency = value ?? 'KES'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            BybitPrimaryButton(
              label: widget.isDeposit ? 'Credit customer' : 'Debit customer',
              onTap: () {
                final amount =
                    double.tryParse(_amountController.text.trim()) ?? 0;
                final customer = _customerController.text.trim();
                if (customer.isEmpty || amount <= 0) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Enter a customer and a positive amount'),
                    ),
                  );
                  return;
                }
                Navigator.of(context).pop(
                  _AssistResult(
                    customer: customer,
                    currency: _currency,
                    amount: amount,
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductCheckbox extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _ProductCheckbox({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return TouchScale(
      onTap: () => onChanged(!value),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: value ? BybitPalette.accent : const Color(0xFF2C2C2E),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 22,
              height: 22,
              margin: const EdgeInsets.only(top: 2),
              decoration: BoxDecoration(
                color: value ? BybitPalette.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: value ? BybitPalette.accent : BybitPalette.muted,
                  width: 1.5,
                ),
              ),
              child:
                  value
                      ? const Icon(Icons.check_rounded, color: Colors.white, size: 16)
                      : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: BybitPalette.muted,
                      fontSize: 12,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductPill extends StatelessWidget {
  final String label;
  final bool enabled;
  final bool pending;

  const _ProductPill({
    required this.label,
    required this.enabled,
    this.pending = false,
  });

  @override
  Widget build(BuildContext context) {
    final color =
        enabled
            ? BybitPalette.green
            : pending
            ? BybitPalette.accent
            : BybitPalette.muted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            enabled ? Icons.check_circle_rounded : Icons.circle_outlined,
            color: color,
            size: 12,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
