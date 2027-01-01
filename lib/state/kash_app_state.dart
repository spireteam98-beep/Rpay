import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import '../models/aml_case.dart';
import '../models/activity_item.dart';
import '../models/kash_account.dart';
import '../models/ledger_entry.dart';
import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../constants/features.dart';

class TransferResult {
  final bool success;
  final String message;
  final String? transactionId;
  // Set when the send is still awaiting fulfillment (e.g. queued for an
  // agent) rather than already complete — lets the UI avoid claiming
  // "Payment Success" for something that hasn't actually happened yet.
  final bool pending;
  // The real fee actually charged, in the source currency — set for paths
  // (like the agent-fulfilled queue) where it isn't the fixed 0 that
  // KashAppState.transferFee() assumes for every M-Pesa/Till send.
  final double? feeCharged;

  const TransferResult._(
    this.success,
    this.message,
    this.transactionId, {
    this.pending = false,
    this.feeCharged,
  });

  const TransferResult.success(
    String message, {
    String? transactionId,
    bool pending = false,
    double? feeCharged,
  }) : this._(true, message, transactionId, pending: pending, feeCharged: feeCharged);

  const TransferResult.failure(String message) : this._(false, message, null);
}

/// KYC tiers with real transaction limits (Phase 1 compliance-by-design).
enum KycTier { tier1, full }

extension KycTierLimits on KycTier {
  String get label => this == KycTier.tier1 ? 'Tier 1' : 'Full KYC';
  double get perTransferLimit => this == KycTier.tier1 ? 500 : 10000;
  double get dailyLimit => this == KycTier.tier1 ? 1000 : 25000;
}

class KashAppState extends ChangeNotifier {
  static const _stateKey = 'kash_app_state_v1';

  /// Demo sanctions screening list — replaced by a real screening vendor
  /// (OFAC/UN/EU consolidated lists) in production.
  static const List<String> _sanctionsList = [
    'blocked trading co',
    'sanctioned',
    'embargo',
    'denied party',
  ];

  final NumberFormat _money = NumberFormat.currency(symbol: '\$');
  // Static metadata (title/icon/rails) from kashAccounts, zeroed out —
  // real balances arrive via syncFromBackend() once there's a session.
  List<KashAccount> _accounts =
      kashAccounts
          .map(
            (account) =>
                account.copyWith(balanceUsd: 0, transactions: const []),
          )
          .toList();
  String _profileName = 'Mohamed Ali';
  String _phoneNumber = '+252 61 000 0000';
  String _email = '';
  String? _avatarUrl;
  String? _walletNumber;
  String? _kycStatus;
  String? _kycRejectReason;
  String? _username;
  String _walletIdType = 'phone';
  bool _phoneVerified = false;
  bool _kycSubmitted = false;
  bool _hasPin = false;
  bool _hasPassword = false;
  bool _biometricEnabled = false;
  bool _trustedDevice = true;
  bool _notifyPush = true;
  bool _notifySms = true;
  bool _notifyEmail = false;
  String _role = 'user';
  int _ledgerSequence = 1004;
  final List<LedgerTransaction> _ledgerTransactions = [];
  final List<Map<String, dynamic>> _frequentRecipients = [];
  final List<AmlCase> _amlCases = [];
  final List<DateTime> _recentTransferTimes = [];
  double _spentToday = 0;
  String _spentDate = '';
  // Non-default currency wallets (KES today, more later) the user has
  // explicitly added — see [visibleAccounts] / [addCurrency].
  final Set<KashAccountType> _addedCurrencyTypes = {};

  KashAppState({String? profileName, String? phoneNumber}) {
    if (profileName != null && profileName.isNotEmpty) {
      _profileName = profileName;
    }
    if (phoneNumber != null && phoneNumber.isNotEmpty) {
      _phoneNumber = phoneNumber;
    }
    _restore();
  }

  /// Overwrites the three account balances with the real Postgres-backed
  /// numbers from the backend (crypto custody, domestic wallet, virtual
  /// bank account) — called once the app has a live session. Leaves local
  /// transaction history / transfers alone; this only fixes the balances.
  Future<void> syncFromBackend() async {
    if (!ApiService.hasSession) return;
    final meFuture = ApiService.me();
    final hybridFuture = ApiService.hybridWallet();
    final bankFuture = ApiService.bankAccount();
    final ledgerFuture = ApiService.ledgerTransactions();
    final frequentRecipientsFuture = ApiService.frequentRecipients();
    final activityFuture = ApiService.activity();

    // Publish the wallet balance as soon as it arrives. Bank-account and
    // ledger endpoints must never hold the dashboard header at its old value.
    final hybrid = await hybridFuture;
    if (hybrid != null) {
      _applyHybridBalances(hybrid);
      _persist();
      notifyListeners();
    }

    final results = await Future.wait<dynamic>([
      meFuture,
      bankFuture,
      ledgerFuture,
      frequentRecipientsFuture,
      activityFuture,
    ]);
    final me = results[0] as Map<String, dynamic>?;
    final bank = results[1] as Map<String, dynamic>?;
    final backendLedger = results[2] as List<dynamic>?;
    final frequentRecipients = results[3] as List<Map<String, dynamic>>?;
    final activity = results[4] as List<dynamic>?;
    if (activity != null) {
      _activity
        ..clear()
        ..addAll(
          activity.whereType<Map>().map(
            (j) => ActivityItem.fromJson(Map<String, dynamic>.from(j)),
          ),
        );
      _activityLoaded = true;
    }
    if (frequentRecipients != null) {
      _frequentRecipients
        ..clear()
        ..addAll(frequentRecipients);
    }
    if (me == null && hybrid == null && bank == null && backendLedger == null) {
      return;
    }

    if (me != null) {
      _profileName = me['full_name'] as String? ?? _profileName;
      _phoneNumber = me['phone'] as String? ?? _phoneNumber;
      _email = me['email'] as String? ?? _email;
      _avatarUrl = me['avatar_url'] as String?;
      _walletNumber = me['wallet_number'] as String?;
      _hasAgent = me['has_agent'] == true;
      _agentName = me['agent_name'] as String?;
      _myAgentStatus = me['my_agent_status'] as String?;
      _myAgentCode = me['my_agent_code'] as String?;
      _agentCode = me['agent_code'] as String?;
      _agentPromptSkippedAt = DateTime.tryParse(
        me['agent_prompt_skipped_at']?.toString() ?? '',
      );
      _kycStatus = me['kyc_status'] as String?;
      _kycRejectReason = me['kyc_reject_reason'] as String?;
      _username = me['username'] as String?;
      _walletIdType = me['wallet_id_type'] as String? ?? _walletIdType;
      _phoneVerified = me['phone_verified'] == true;
      final kycTier = me['kyc_tier'];
      _kycSubmitted = kycTier is num ? kycTier >= 2 : _kycSubmitted;
      _role = me['role'] as String? ?? _role;
      _hasPin = me['has_pin'] == true;
      _hasPassword = me['has_password'] == true;
      if (me.containsKey('notify_push')) _notifyPush = me['notify_push'] == true;
      if (me.containsKey('notify_email')) _notifyEmail = me['notify_email'] == true;
    }

    _accounts =
        _accounts.map((account) {
          switch (account.type) {
            case KashAccountType.walletUsd:
              return account;
            case KashAccountType.walletKes:
              return account;
            case KashAccountType.walletUsdt:
            case KashAccountType.walletUsdc:
              return account;
            case KashAccountType.crypto:
              return account;
            case KashAccountType.bank:
              if (bank == null) return account;
              final accountInfo = bank['account'] as Map<String, dynamic>?;
              final accountNumber = accountInfo?['account_number'] as String?;
              // No banking balance concept yet (Phase 5 per the roadmap) — a
              // real account number with a $0 balance is accurate, not a bug.
              return account.copyWith(
                balanceUsd: 0,
                status:
                    (accountNumber == null || accountNumber.isEmpty)
                        ? account.status
                        : 'Account $accountNumber · IBAN pending EMI phase',
              );
          }
        }).toList();

    if (backendLedger != null) {
      _ledgerTransactions
        ..clear()
        ..addAll(_parseBackendLedger(backendLedger));
    }

    _persist();
    notifyListeners();
  }

  void _applyHybridBalances(Map<String, dynamic> hybrid) {
    final fiat = hybrid['fiat'] as Map<String, dynamic>?;
    final crypto = hybrid['crypto'] as Map<String, dynamic>?;
    final usd = _asDouble(fiat?['USD']);
    final kes = _asDouble(fiat?['KES']);
    final kesPerUsd = _asDouble(fiat?['kesPerUsd']);
    if (kesPerUsd > 0) _kesPerUsd = kesPerUsd;
    final held = fiat?['onHold'];
    if (held is Map) {
      _onHold['USD'] = _asDouble(held['USD']);
      _onHold['KES'] = _asDouble(held['KES']);
    }
    final kesAsUsd = kesPerUsd > 0 ? kes / kesPerUsd : 0.0;
    // Money in the KES wallet (from a conversion, M-Pesa top-up or transfer)
    // always makes that wallet visible, so it can be sent to M-Pesa.
    if (kes > 0) _addedCurrencyTypes.add(KashAccountType.walletKes);
    final cryptoTotal = _asDouble(crypto?['totalUsd']);
    final depositAddress = crypto?['depositAddress'] as String?;
    // USDT / USDC (1 coin = 1 USD). The server sends balances only, never an
    // address: customers only ever see their Wallet ID.
    final coins = hybrid['stablecoins'] as Map<String, dynamic>?;
    _stablecoinsAvailable = coins?['available'] == true;
    _stablecoinFeePercent = _asDouble(coins?['feePercent']);
    final usdt = _asDouble(coins?['USDT']);
    final usdc = _asDouble(coins?['USDC']);

    _accounts =
        _accounts.map((account) {
          switch (account.type) {
            case KashAccountType.walletUsd:
              return account.copyWith(balanceUsd: usd, nativeAmount: usd);
            case KashAccountType.walletKes:
              return account.copyWith(
                balanceUsd: kesAsUsd.toDouble(),
                nativeAmount: kes,
              );
            case KashAccountType.walletUsdt:
              return account.copyWith(balanceUsd: usdt, nativeAmount: usdt);
            case KashAccountType.walletUsdc:
              return account.copyWith(balanceUsd: usdc, nativeAmount: usdc);
            case KashAccountType.crypto:
              return account.copyWith(
                balanceUsd: cryptoTotal,
                nativeAmount: cryptoTotal,
                status:
                    (depositAddress == null || depositAddress.isEmpty)
                        ? account.status
                        : 'Deposit address $depositAddress',
              );
            case KashAccountType.bank:
              return account;
          }
        }).toList();
  }

  // ── Getters ─────────────────────────────────────────────────────
  List<KashAccount> get accounts => List.unmodifiable(_accounts);

  /// The accounts actually shown in the app — Fareenn USD always, plus any
  /// other currency (KES today, more later) the user has added via
  /// [addCurrency]. Crypto custody and the virtual bank account stay in
  /// [_accounts] (kept in sync in the background) but are hidden from the
  /// UI until later.
  List<KashAccount> get visibleAccounts => List.unmodifiable(
    _accounts.where(
      (account) =>
          account.isVisible &&
          (stablecoinAccountTypes.contains(account.type)
              ? stablecoinsOn
              : (account.isDefaultCurrency ||
                  _addedCurrencyTypes.contains(account.type))),
    ),
  );

  /// USDT / USDC shown and usable: built with STABLECOIN_FEATURES and
  /// switched on by the admin on the server.
  bool get stablecoinsOn => stablecoinFeaturesEnabled && _stablecoinsAvailable;
  bool _stablecoinsAvailable = false;
  double _stablecoinFeePercent = 1;

  /// Fareenn's conversion fee for USDT / USDC, in percent.
  double get stablecoinFeePercent => _stablecoinFeePercent;

  /// What the customer can spend in [currency] (USD or KES): that wallet
  /// plus, when it runs short, their USDT / USDC converted behind the
  /// scenes (after the conversion fee). Mirrors the server's cover rule.
  double spendableIn(String currency) {
    final fiat = accountByType(
      currency == 'KES' ? KashAccountType.walletKes : KashAccountType.walletUsd,
    ).nativeAmount;
    if (!stablecoinsOn) return fiat;
    final coinsUsd =
        accountByType(KashAccountType.walletUsdt).nativeAmount +
        accountByType(KashAccountType.walletUsdc).nativeAmount;
    final net = coinsUsd * (1 - _stablecoinFeePercent / 100);
    return fiat + (currency == 'KES' ? net * _kesPerUsd : net);
  }

  /// Currencies the user could add but hasn't yet (KES today — any other
  /// non-default currency wallet added to [kashAccounts] later shows up
  /// here automatically, no extra code needed).
  List<KashAccount> get addableCurrencies => List.unmodifiable(
    _accounts.where(
      (account) =>
          account.isVisible &&
          !stablecoinAccountTypes.contains(account.type) &&
          !account.isDefaultCurrency &&
          !_addedCurrencyTypes.contains(account.type),
    ),
  );

  /// The backend's USD→KES rate (KES_PER_USD), refreshed with balances.
  double _kesPerUsd = 129;
  double get kesPerUsd => _kesPerUsd;

  /// Money already taken from each wallet for Waafi / M-Pesa sends that
  /// Fareenn hasn't paid out yet ("on hold"), by currency.
  final Map<String, double> _onHold = {'USD': 0, 'KES': 0};
  double onHold(String currency) => _onHold[currency] ?? 0;

  bool isCurrencyAdded(KashAccountType type) =>
      accountByType(type).isDefaultCurrency || _addedCurrencyTypes.contains(type);

  /// Unlocks a non-default currency wallet (e.g. KES) for this user —
  /// it starts showing up in [visibleAccounts] and anywhere that reads it.
  void addCurrency(KashAccountType type) {
    if (!_addedCurrencyTypes.add(type)) return;
    _persist();
    notifyListeners();
  }
  /// The customer's real transactions (newest first), from /wallet/activity.
  final List<ActivityItem> _activity = [];
  bool _activityLoaded = false;
  List<ActivityItem> get activity => List.unmodifiable(_activity);
  bool get activityLoaded => _activityLoaded;

  List<LedgerTransaction> get ledgerTransactions =>
      List.unmodifiable(_ledgerTransactions);
  List<LedgerEntry> get ledgerEntries => List.unmodifiable(
    _ledgerTransactions.expand((transaction) => transaction.entries).toList(),
  );
  List<AmlCase> get amlCases => List.unmodifiable(_amlCases);
  List<Map<String, dynamic>> get frequentRecipients =>
      List.unmodifiable(_frequentRecipients);
  int get openAmlCases =>
      _amlCases.where((amlCase) => amlCase.status == 'Open').length;
  String get profileName => _profileName;
  String get phoneNumber => _phoneNumber;
  String get email => _email;
  String? get avatarUrl => _avatarUrl;

  /// Short Fareenn account number, issued once KYC is approved.
  String? get walletNumber => _walletNumber;

  // ── Referring agent ──────────────────────────────────────────────
  bool _hasAgent = false;
  String? _agentName;
  String? _myAgentStatus; // this user's own agent application, if any
  DateTime? _agentPromptSkippedAt;
  bool get hasAgent => _hasAgent;
  String? get agentName => _agentName;
  String? get myAgentStatus => _myAgentStatus;
  bool get isActiveAgent => _myAgentStatus == 'ACTIVE';
  String? _myAgentCode; // this user's own agent code, if they are an agent
  String? _agentCode; // the code of the agent who brought this user in

  /// The code an invite carries: your own if you're an active agent,
  /// otherwise your agent's, so the people you invite join the same agent.
  String? get inviteAgentCode =>
      isActiveAgent ? _myAgentCode : (_hasAgent ? _agentCode : null);

  /// Ask for the referring agent's code: not linked yet, not an agent
  /// themselves, and not skipped in the last 24 hours.
  bool get shouldAskAgentCode {
    if (!ApiService.hasSession || _hasAgent || _myAgentStatus != null) {
      return false;
    }
    final skipped = _agentPromptSkippedAt;
    return skipped == null ||
        DateTime.now().difference(skipped) > const Duration(hours: 24);
  }

  void markAgentLinked(String name) {
    _hasAgent = true;
    _agentName = name;
    notifyListeners();
  }

  void markAgentPromptSkipped() {
    _agentPromptSkippedAt = DateTime.now();
    notifyListeners();
  }

  void markAgentApplied() {
    _myAgentStatus ??= 'PENDING_REVIEW';
    notifyListeners();
  }

  /// PENDING_REVIEW, APPROVED or REJECTED (null before KYC was submitted).
  String? get kycStatus => _kycStatus;
  String? get kycRejectReason => _kycRejectReason;
  String? get username => _username;
  String get walletIdType => _walletIdType;

  /// The identifier this user hands out to receive money — whichever of
  /// phone / email / username they chose as their Wallet ID during signup.
  String get walletId {
    switch (_walletIdType) {
      case 'email':
        return _email;
      case 'username':
        return _username ?? _phoneNumber;
      case 'phone':
      default:
        return _phoneNumber;
    }
  }

  void setWalletIdLocal({required String type, String? username}) {
    _walletIdType = type;
    if (username != null) _username = username;
    _persist();
    notifyListeners();
  }

  bool get phoneVerified => _phoneVerified;
  bool get kycSubmitted => _kycSubmitted;
  bool get hasPin => _hasPin;
  bool get hasPassword => _hasPassword;
  bool get biometricEnabled => _biometricEnabled;
  bool get trustedDevice => _trustedDevice;
  bool get notifyPush => _notifyPush;
  bool get notifySms => _notifySms;
  bool get notifyEmail => _notifyEmail;
  bool get isAdmin => _role == 'admin';
  String get firstName => _profileName.split(' ').first;
  KycTier get tier => _kycSubmitted ? KycTier.full : KycTier.tier1;
  String get kycTier => tier.label;
  String get kycLimitSummary =>
      '${_money.format(tier.perTransferLimit)} per transfer · ${_money.format(tier.dailyLimit)} daily';
  double get spentToday => _spentDate == _todayKey() ? _spentToday : 0;
  double get remainingDailyLimit =>
      (tier.dailyLimit - spentToday).clamp(0, tier.dailyLimit);
  String get totalBalance => _money.format(
    visibleAccounts.fold<double>(
      0,
      (total, account) => total + account.balanceUsd,
    ),
  );

  List<KashTransaction> get recentTransactions {
    return visibleAccounts
        .expand((account) => account.transactions)
        .take(6)
        .toList();
  }

  KashAccount accountByType(KashAccountType type) {
    return _accounts.firstWhere((account) => account.type == type);
  }

  static double _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? 0;
  }

  // ── Identity ────────────────────────────────────────────────────
  void completeSignup({
    required String fullName,
    required String phoneNumber,
    String? email,
  }) {
    _profileName = fullName.trim().isEmpty ? 'Mohamed Ali' : fullName.trim();
    _phoneNumber =
        phoneNumber.trim().isEmpty ? '+252 61 000 0000' : phoneNumber.trim();
    if (email != null && email.trim().isNotEmpty) _email = email.trim();
    _persist();
    notifyListeners();
  }

  void verifyPhone() {
    _phoneVerified = true;
    _persist();
    notifyListeners();
  }

  void updateProfileNameLocal(String fullName) {
    _profileName = fullName;
    _persist();
    notifyListeners();
  }

  void updateEmailLocal(String email) {
    _email = email;
    _persist();
    notifyListeners();
  }

  void updateAvatarLocal(String avatarUrl) {
    _avatarUrl = avatarUrl;
    _persist();
    notifyListeners();
  }

  void submitKyc({required bool fullVerification}) {
    _kycSubmitted = fullVerification;
    _persist();
    notifyListeners();
  }

  void markPinSet() {
    _hasPin = true;
    _persist();
    notifyListeners();
  }

  void setBiometricEnabled(bool value) {
    _biometricEnabled = value;
    AuthService.setBiometricLock(value);
    _persist();
    notifyListeners();
  }

  void setTrustedDevice(bool value) {
    _trustedDevice = value;
    _persist();
    notifyListeners();
  }

  void setNotificationPrefs({bool? push, bool? sms, bool? email}) {
    if (push != null) _notifyPush = push;
    if (sms != null) _notifySms = sms;
    if (email != null) _notifyEmail = email;
    _persist();
    notifyListeners();
    // Real notifications (services/notify.js) are gated server-side on
    // these — without this sync the backend never learns a toggle changed.
    ApiService.setNotificationPrefs(push: _notifyPush, email: _notifyEmail);
  }

  // ── Money movement ──────────────────────────────────────────────
  /// Send to a Waafi (+252) or M-Pesa number. The money is held and paid
  /// out by Fareenn; the user is notified once it's paid.
  Future<TransferResult> sendToMobile({
    required String rail,
    required String sourceCurrency,
    required double amount,
    required String phone,
  }) async {
    if (!ApiService.hasSession) {
      return const TransferResult.failure('Sign in to send money.');
    }
    try {
      final response = await ApiService.sendToMobile(
        rail: rail,
        sourceCurrency: sourceCurrency,
        amount: amount,
        phone: phone,
      );
      try {
        await syncFromBackend();
      } catch (_) {
        // The next refresh reconciles the balance.
      }
      final movement = response['movement'] as Map<String, dynamic>?;
      return TransferResult.success(
        response['message'] as String? ?? 'On hold while we send it.',
        transactionId: movement?['id']?.toString(),
        pending: true,
      );
    } on ApiException catch (err) {
      return TransferResult.failure(err.message);
    } catch (_) {
      return const TransferResult.failure(
        'Could not reach Fareenn. Check your connection and try again.',
      );
    }
  }

  Future<TransferResult> submitTransfer({
    required KashAccountType sourceType,
    required String rail,
    required String recipient,
    required double amount,
    String? fxOfferId,
  }) async {
    if (amount <= 0) {
      return const TransferResult.failure('Enter an amount greater than 0.');
    }

    if (recipient.trim().isEmpty) {
      return const TransferResult.failure('Add a recipient before review.');
    }

    if (ApiService.hasSession && rail == 'Fareenn') {
      try {
        final response = await ApiService.createP2pTransfer(
          recipient: recipient.trim(),
          currency: sourceType == KashAccountType.walletKes ? 'KES' : 'USD',
          amount: amount,
          memo: 'Hybrid wallet transfer',
        );
        final transfer = response['transfer'] as Map<String, dynamic>?;
        await syncFromBackend();
        return TransferResult.success(
          '${_money.format(amount)} sent through Fareenn.',
          transactionId: transfer?['id']?.toString(),
        );
      } on ApiException catch (err) {
        return TransferResult.failure(err.message);
      } catch (_) {
        return const TransferResult.failure(
          'Could not reach the live transfer service. Try again.',
        );
      }
    }

    // M-Pesa (phone or Till) can be funded from either wallet (see
    // SendMoneyScreen._channelList). KES-sourced amounts go straight to
    // Paystack, using the backend's own exchange rate (see
    // ApiService.submitMobileMoneyWithdrawal for why this side never does
    // that math). USD-sourced sends go through the agent FX marketplace
    // instead — `fxOfferId` (the specific agent rate the customer picked)
    // is required for those and ignored otherwise.
    if (ApiService.hasSession && (rail == 'M-Pesa' || rail == 'M-Pesa Till')) {
      final sourceCurrency = sourceType == KashAccountType.walletUsd ? 'USD' : 'KES';
      final isTill = rail == 'M-Pesa Till';
      try {
        final response = await ApiService.submitMobileMoneyWithdrawal(
          rail: rail,
          amount: amount,
          phone: isTill ? null : recipient.trim(),
          tillNumber: isTill ? recipient.trim() : null,
          sourceCurrency: sourceCurrency,
          fxOfferId: fxOfferId,
        );
        // The payout has already been accepted at this point. Refreshing the
        // wallet is best-effort: a timeout from any of the dashboard's
        // follow-up endpoints must not turn a successful M-Pesa payout into
        // a false "could not reach the transfer service" result.
        try {
          await syncFromBackend();
        } catch (_) {
          // The next normal app refresh will reconcile the balance/ledger.
        }
        final movement = response?['movement'] as Map<String, dynamic>?;
        final status = movement?['status'] as String?;
        final feeUsd = double.tryParse(movement?['fee_usd']?.toString() ?? '');
        return TransferResult.success(
          response?['message'] as String? ?? 'Withdrawal submitted.',
          pending: status == 'PENDING_AGENT',
          feeCharged: feeUsd,
        );
      } on ApiException catch (err) {
        return TransferResult.failure(err.message);
      } catch (_) {
        return const TransferResult.failure(
          'Could not reach the live transfer service. Try again.',
        );
      }
    }

    // ── Compliance checks (Phase 1) ──────────────────────────────
    final sanctionsHit = _screenSanctions(recipient);
    if (sanctionsHit != null) {
      _openCase(
        AmlCaseKind.sanctionsHit,
        recipient.trim(),
        'Recipient matched screening term "$sanctionsHit". Transfer blocked pending review.',
      );
      _persist();
      notifyListeners();
      return const TransferResult.failure(
        'Transfer blocked: recipient requires compliance review.',
      );
    }

    if (amount > tier.perTransferLimit) {
      _openCase(
        AmlCaseKind.limitBreach,
        recipient.trim(),
        'Attempted ${_money.format(amount)} vs ${tier.label} per-transfer limit ${_money.format(tier.perTransferLimit)}.',
      );
      _persist();
      notifyListeners();
      return TransferResult.failure(
        '${tier.label} limit is ${_money.format(tier.perTransferLimit)} per transfer. Complete KYC to raise limits.',
      );
    }

    if (amount > remainingDailyLimit) {
      return TransferResult.failure(
        'Daily limit reached: ${_money.format(remainingDailyLimit)} remaining today on ${tier.label}.',
      );
    }

    final source = accountByType(sourceType);
    final fee = transferFee(rail);
    final debit = amount + fee;
    final transactionId = _nextTransactionId();
    final postedAt = DateTime.now();

    if (source.balanceUsd < debit) {
      return TransferResult.failure('Not enough balance in ${source.title}.');
    }

    // Velocity monitoring: many transfers in a short window gets flagged
    // (transaction still proceeds; the case lands in the Ops queue).
    _recentTransferTimes.add(postedAt);
    _recentTransferTimes.removeWhere(
      (time) => postedAt.difference(time).inMinutes >= 10,
    );
    if (_recentTransferTimes.length >= 4) {
      _openCase(
        AmlCaseKind.velocity,
        _profileName,
        '${_recentTransferTimes.length} transfers within 10 minutes.',
      );
      _recentTransferTimes.clear();
    }

    final transaction = KashTransaction(
      title: recipient.trim(),
      subtitle: '$rail transfer queued',
      amount: '-${_money.format(debit)}',
      icon: Icons.north_east_rounded,
    );

    _accounts =
        _accounts.map((account) {
          if (account.type != sourceType) return account;
          return account.copyWith(
            balanceUsd: account.balanceUsd - debit,
            transactions: [transaction, ...account.transactions],
          );
        }).toList();

    _ledgerTransactions.insert(
      0,
      LedgerTransaction(
        id: transactionId,
        postedAt: postedAt,
        title: recipient.trim(),
        rail: rail,
        status: 'Queued',
        entries: [
          LedgerEntry(
            id: '$transactionId-1',
            transactionId: transactionId,
            postedAt: postedAt,
            accountType: sourceType,
            direction: LedgerDirection.debit,
            amountUsd: debit,
            accountName: source.title,
            memo: 'Customer wallet balance reduced',
          ),
          LedgerEntry(
            id: '$transactionId-2',
            transactionId: transactionId,
            postedAt: postedAt,
            accountType: sourceType,
            direction: LedgerDirection.credit,
            amountUsd: amount,
            accountName: '$rail clearing',
            memo: 'Outbound transfer payable',
          ),
          if (fee > 0)
            LedgerEntry(
              id: '$transactionId-3',
              transactionId: transactionId,
              postedAt: postedAt,
              accountType: sourceType,
              direction: LedgerDirection.credit,
              amountUsd: fee,
              accountName: 'Fee revenue',
              memo: 'Rail fee',
            ),
        ],
      ),
    );

    _recordDailySpend(amount + fee);
    _persist();
    notifyListeners();
    return TransferResult.success(
      '${_money.format(amount)} transfer queued through $rail.',
      transactionId: transactionId,
    );
  }

  /// Converts between the user's own Fareenn USD and Fareenn KES wallets at
  /// the backend's fixed rate — the "intentionally convert to USD" bridge.
  /// Requires a live session; there's no offline/local simulation of this
  /// since the rate and the ledger posting both live on the backend.
  Future<TransferResult> convertCurrency({
    required String from,
    required String to,
    required double amount,
  }) async {
    if (amount <= 0) {
      return const TransferResult.failure('Enter an amount greater than 0.');
    }
    if (!ApiService.hasSession) {
      return const TransferResult.failure(
        'Sign in to convert.',
      );
    }
    try {
      final response = await ApiService.convert(
        from: from,
        to: to,
        amount: amount,
      );
      if (to == 'KES') addCurrency(KashAccountType.walletKes);
      await syncFromBackend();
      final converted = (response['convertedAmount'] as num).toDouble();
      return TransferResult.success(
        to == 'KES'
            ? 'Converted ${amount.toStringAsFixed(2)} $from to ${converted.toStringAsFixed(2)} KES. You can now send it to M-Pesa.'
            : 'Converted ${amount.toStringAsFixed(2)} $from to ${converted.toStringAsFixed(2)} $to.',
      );
    } on ApiException catch (err) {
      return TransferResult.failure(err.message);
    } catch (_) {
      return const TransferResult.failure(
        'Could not reach the conversion service. Try again.',
      );
    }
  }

  double transferFee(String rail) {
    switch (rail) {
      case 'Fareenn':
        return 0;
      // No fee for now — the real Paystack payout (services/paystackTransfers.js)
      // doesn't deduct one either. Left at 0 until an admin-configurable fee
      // is built; don't let this drift from the backend in the meantime.
      case 'M-Pesa':
      case 'M-Pesa Till':
        return 0;
      case 'Crypto address':
        return 1.25;
      case 'Bank account':
        return 0.75;
      default:
        return 0.30;
    }
  }

  List<LedgerTransaction> _parseBackendLedger(List<dynamic> rows) {
    return rows.map((row) {
      final tx = Map<String, dynamic>.from(row as Map);
      final id = tx['id'].toString();
      final postedAt =
          DateTime.tryParse(tx['posted_at']?.toString() ?? '') ??
          DateTime.now();
      final entries =
          ((tx['entries'] as List?) ?? []).asMap().entries.map((entry) {
            final value = Map<String, dynamic>.from(entry.value as Map);
            final direction = value['direction']?.toString().toLowerCase();
            final accountName = value['account_name']?.toString() ?? 'Ledger';
            return LedgerEntry(
              id: '$id-${entry.key + 1}',
              transactionId: id,
              postedAt: postedAt,
              accountType: _accountTypeFor(accountName, tx['rail']?.toString()),
              direction:
                  direction == 'debit'
                      ? LedgerDirection.debit
                      : LedgerDirection.credit,
              amountUsd:
                  double.tryParse(value['amount_usd']?.toString() ?? '') ??
                  0,
              accountName: accountName,
              memo: value['memo']?.toString() ?? '',
            );
          }).toList();
      return LedgerTransaction(
        id: id,
        postedAt: postedAt,
        title: tx['title']?.toString() ?? 'Ledger transaction',
        rail: tx['rail']?.toString() ?? 'Fareenn',
        status: tx['status']?.toString() ?? 'Posted',
        entries: entries,
      );
    }).toList();
  }

  KashAccountType _accountTypeFor(String accountName, String? rail) {
    final value = '${accountName.toLowerCase()} ${rail?.toLowerCase() ?? ''}';
    if (value.contains('crypto') ||
        value.contains('custody') ||
        value.contains('btc') ||
        value.contains('eth') ||
        value.contains('usdt')) {
      return KashAccountType.crypto;
    }
    if (value.contains('bank') || value.contains('virtual')) {
      return KashAccountType.bank;
    }
    if (value.contains('kes') ||
        value.contains('m-pesa') ||
        value.contains('mpesa')) {
      return KashAccountType.walletKes;
    }
    return KashAccountType.walletUsd;
  }

  // ── AML ─────────────────────────────────────────────────────────
  void clearAmlCase(String id) {
    final index = _amlCases.indexWhere((amlCase) => amlCase.id == id);
    if (index == -1) return;
    _amlCases[index] = _amlCases[index].copyWith(status: 'Cleared');
    _persist();
    notifyListeners();
  }

  String? _screenSanctions(String recipient) {
    final normalized = recipient.trim().toLowerCase();
    for (final term in _sanctionsList) {
      if (normalized.contains(term)) return term;
    }
    return null;
  }

  void _openCase(AmlCaseKind kind, String subject, String details) {
    _amlCases.insert(
      0,
      AmlCase(
        id: 'AML-${DateTime.now().millisecondsSinceEpoch}',
        createdAt: DateTime.now(),
        kind: kind,
        subject: subject,
        details: details,
      ),
    );
  }

  void _recordDailySpend(double amount) {
    final today = _todayKey();
    if (_spentDate != today) {
      _spentDate = today;
      _spentToday = 0;
    }
    _spentToday += amount;
  }

  String _todayKey() => DateFormat('yyyy-MM-dd').format(DateTime.now());

  // ── Persistence ─────────────────────────────────────────────────
  void _persist() {
    final state = {
      'profileName': _profileName,
      'phoneNumber': _phoneNumber,
      'email': _email,
      'avatarUrl': _avatarUrl,
      'username': _username,
      'walletIdType': _walletIdType,
      'phoneVerified': _phoneVerified,
      'kycSubmitted': _kycSubmitted,
      'hasPin': _hasPin,
      'hasPassword': _hasPassword,
      'biometricEnabled': _biometricEnabled,
      'trustedDevice': _trustedDevice,
      'notifyPush': _notifyPush,
      'notifySms': _notifySms,
      'notifyEmail': _notifyEmail,
      'role': _role,
      'ledgerSequence': _ledgerSequence,
      'spentToday': _spentToday,
      'spentDate': _spentDate,
      'addedCurrencyTypes':
          _addedCurrencyTypes.map((type) => type.index).toList(),
      'accounts':
          _accounts
              .map(
                (account) => {
                  'type': account.type.index,
                  'balanceUsd': account.balanceUsd,
                  'nativeAmount': account.nativeAmount,
                  'status': account.status,
                  'transactions':
                      account.transactions
                          .map((transaction) => transaction.toJson())
                          .toList(),
                },
              )
              .toList(),
      'ledger':
          _ledgerTransactions
              .map((transaction) => transaction.toJson())
              .toList(),
      'amlCases': _amlCases.map((amlCase) => amlCase.toJson()).toList(),
    };
    AuthService.prefs.setString(_stateKey, jsonEncode(state));
  }

  bool _restore() {
    final raw = AuthService.prefs.getString(_stateKey);
    if (raw == null || raw.isEmpty) return false;
    try {
      final state = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      _profileName = state['profileName'] as String? ?? _profileName;
      _phoneNumber = state['phoneNumber'] as String? ?? _phoneNumber;
      _email = state['email'] as String? ?? _email;
      _avatarUrl = state['avatarUrl'] as String?;
      _username = state['username'] as String?;
      _walletIdType = state['walletIdType'] as String? ?? _walletIdType;
      _phoneVerified = state['phoneVerified'] as bool? ?? false;
      _kycSubmitted = state['kycSubmitted'] as bool? ?? false;
      _hasPin = state['hasPin'] as bool? ?? false;
      _hasPassword = state['hasPassword'] as bool? ?? false;
      _biometricEnabled = state['biometricEnabled'] as bool? ?? false;
      _trustedDevice = state['trustedDevice'] as bool? ?? true;
      _notifyPush = state['notifyPush'] as bool? ?? true;
      _notifySms = state['notifySms'] as bool? ?? true;
      _notifyEmail = state['notifyEmail'] as bool? ?? false;
      _role = state['role'] as String? ?? 'user';
      _ledgerSequence = state['ledgerSequence'] as int? ?? 1004;
      _spentToday = (state['spentToday'] as num?)?.toDouble() ?? 0;
      _spentDate = state['spentDate'] as String? ?? '';
      _addedCurrencyTypes
        ..clear()
        ..addAll(
          ((state['addedCurrencyTypes'] as List?) ?? []).map(
            (i) => KashAccountType.values[i as int],
          ),
        );

      final storedAccounts = (state['accounts'] as List?) ?? [];
      _accounts =
          kashAccounts.map((template) {
            final match = storedAccounts.cast<Map>().firstWhere(
              (stored) => stored['type'] == template.type.index,
              orElse: () => const {},
            );
            if (match.isEmpty) {
              return template.copyWith(balanceUsd: 0, transactions: const []);
            }
            return template.copyWith(
              balanceUsd: (match['balanceUsd'] as num?)?.toDouble() ?? 0,
              nativeAmount: (match['nativeAmount'] as num?)?.toDouble() ?? 0,
              status: match['status'] as String? ?? template.status,
              transactions:
                  ((match['transactions'] as List?) ?? [])
                      .map(
                        (transaction) => KashTransaction.fromJson(
                          Map<String, dynamic>.from(transaction as Map),
                        ),
                      )
                      .toList(),
            );
          }).toList();

      _ledgerTransactions
        ..clear()
        ..addAll(
          ((state['ledger'] as List?) ?? []).map(
            (transaction) => LedgerTransaction.fromJson(
              Map<String, dynamic>.from(transaction as Map),
            ),
          ),
        );

      _amlCases
        ..clear()
        ..addAll(
          ((state['amlCases'] as List?) ?? []).map(
            (amlCase) =>
                AmlCase.fromJson(Map<String, dynamic>.from(amlCase as Map)),
          ),
        );

      return _ledgerTransactions.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Wipes persisted money state (used by Ops console for pilot resets).
  void resetSandbox() {
    AuthService.prefs.remove(_stateKey);
    _accounts =
        List<KashAccount>.from(kashAccounts).map((account) {
          return account.copyWith(balanceUsd: 0, transactions: const []);
        }).toList();
    _ledgerTransactions.clear();
    _amlCases.clear();
    _spentToday = 0;
    _spentDate = '';
    _ledgerSequence = 1004;
    _addedCurrencyTypes.clear();
    _persist();
    notifyListeners();
    syncFromBackend();
  }

  String _nextTransactionId() {
    _ledgerSequence++;
    return 'WYK-${_ledgerSequence.toString().padLeft(6, '0')}';
  }
}
