import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugPrint, defaultTargetPlatform, kDebugMode, kIsWeb, TargetPlatform;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'auth_service.dart';

/// Bridge to the Fareenn backend (backend/ folder — Node + Postgres).
/// This app requires a live backend session and does not use local sandbox-only mode.
class ApiService {
  /// Backend URL, overridable at build time with `--dart-define=API_BASE_URL=`.
  /// Defaults to the Railway backend (fareenn-api, production).
  static const String _baseUrlOverride = String.fromEnvironment('API_BASE_URL');

  /// Debug builds use the local backend except on iOS, where the deployed
  /// API is the useful default for simulator/device runs. Any target can be
  /// overridden with `--dart-define=API_BASE_URL=...`.
  static String get baseUrl {
    if (_baseUrlOverride.isNotEmpty) return _baseUrlOverride;
    if (kDebugMode &&
        (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS)) {
      return 'http://localhost:8080';
    }
    return 'https://fareenn-api-production.up.railway.app';
  }

  /// Stripe publishable key (safe to ship client-side by design).
  /// Overridable with `--dart-define=STRIPE_PUBLISHABLE_KEY=`.
  static const String stripePublishableKey = String.fromEnvironment(
    'STRIPE_PUBLISHABLE_KEY',
    defaultValue:
        'pk_live_51RdTmVP6aNiJxRzPl7AiE5MTIrm2pGCIuMfQ0pYIbCrT62GZjtMiOA6APngCOVPmtQwfY1dRgNJKr5fgqIBuUsbg00zyyRnl1M',
  );
  static const _tokenKey = 'api_jwt';
  // Render's free tier spins the backend down after 15 minutes idle, and a
  // cold start can take 30-50s — a short timeout here just turns "the
  // server is waking up" into a false "can't reach backend" error.
  static const Duration _timeout = Duration(seconds: 25);

  static SharedPreferences get _prefs => AuthService.prefs;

  static String? get token => _prefs.getString(_tokenKey);
  static bool get hasSession => token != null && token!.isNotEmpty;

  static Map<String, String> _headers({bool authed = false}) => {
    'Content-Type': 'application/json',
    if (authed && token != null) 'Authorization': 'Bearer $token',
  };

  /// True when the backend answers /health.
  static Future<bool> isUp() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/health'))
          .timeout(_timeout);
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// GET /app/version?build=N — the force-update check (see
  /// UpdateService). Returns null if the backend can't be reached, so a
  /// flaky connection never blocks the app from opening.
  static Future<Map<String, dynamic>?> appVersion(int buildNumber) async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/app/version?build=$buildNumber'))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Fire-and-forget ping sent as soon as the app starts, so a sleeping
  /// Render instance is already waking up in the background by the time the
  /// user reaches a screen that actually needs it — shortens or avoids the
  /// cold-start wait on the first real request entirely.
  static void warmUp() {
    unawaited(_warmUp());
  }

  static Future<void> _warmUp() async {
    try {
      await http
          .get(Uri.parse('$baseUrl/health'))
          .timeout(const Duration(seconds: 60));
    } on Exception catch (error) {
      debugPrint('[ApiService] Backend warm-up failed: $error');
    }
  }

  /// Registers on the backend; returns the on-chain deposit address.
  /// Password is the primary sign-in credential; email OTP sign-in remains
  /// available as an alternative via [requestLoginOtp]/[verifyLoginOtp].
  /// If the backend is unreachable, signup fails with an error.
  static Future<String?> signup({
    required String fullName,
    required String email,
    required String phone,
    required String password,
    String? agentCode,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/signup'),
            headers: _headers(),
            body: jsonEncode({
              'fullName': fullName,
              'email': email,
              'phone': phone,
              'password': password,
              if (agentCode != null && agentCode.isNotEmpty)
                'agentCode': agentCode,
            }),
          )
          .timeout(_timeout);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 201) {
        await _prefs.setString(_tokenKey, body['token'] as String);
        return body['ethAddress'] as String?;
      }
      throw ApiException(body['error'] as String? ?? 'Signup failed');
    } on ApiException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Signs in with email + password; true on success, false on bad
  /// credentials, null if the backend is unreachable.
  static Future<bool?> login({
    required String email,
    required String password,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/login'),
            headers: _headers(),
            body: jsonEncode({'email': email, 'password': password}),
          )
          .timeout(_timeout);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        await _prefs.setString(_tokenKey, body['token'] as String);
        return true;
      }
      throw ApiException(
        body['error'] as String? ?? 'Incorrect email or password',
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Exchanges a Firebase ID token (after Apple or Google confirmed the
  /// account) for a backend session. Works for both new and returning users;
  /// the result says which onboarding steps are still missing.
  static Future<FirebaseSignInResult> firebaseLogin({
    required String idToken,
  }) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/auth/firebase'),
            headers: _headers(),
            body: jsonEncode({'idToken': idToken}),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server at $baseUrl. "
        'Is the backend running?',
      );
    }
    final body = _decodeObject(res.body);
    if ((res.statusCode == 200 || res.statusCode == 201) &&
        body['token'] is String) {
      await _prefs.setString(_tokenKey, body['token'] as String);
      return FirebaseSignInResult.fromJson(body);
    }
    if (res.statusCode == 404) {
      throw ApiException(
        'The server at $baseUrl does not support Firebase sign-in yet '
        '(POST /auth/firebase not found). Start the local backend or '
        'deploy the latest backend.',
      );
    }
    throw ApiException(
      body['error'] as String? ??
          'Sign-in failed (server returned ${res.statusCode}).',
    );
  }

  /// Parses a JSON object body; returns {} for HTML/empty error pages.
  static Map<String, dynamic> _decodeObject(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return <String, dynamic>{};
  }

  /// Profile step after provider sign-in: first/last name and an E.164 phone.
  static Future<void> completeProfile({
    required String firstName,
    required String lastName,
    required String phone,
    required String gender,
    required String address,
    required String idType,
    required String idNumber,
    required String regionCode,
    required List<int> idFrontBytes,
    required String idFrontContentType,
    required List<int> idBackBytes,
    required String idBackContentType,
    required List<int> selfieBytes,
    required String selfieContentType,
  }) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/auth/profile/complete'),
            headers: _headers(authed: true),
            body: jsonEncode({
              'firstName': firstName,
              'lastName': lastName,
              'phone': phone,
              'gender': gender,
              'address': address,
              'idType': idType,
              'idNumber': idNumber,
              'regionCode': regionCode,
              'idFrontBase64': base64Encode(idFrontBytes),
              'idFrontContentType': idFrontContentType,
              'idBackBase64': base64Encode(idBackBytes),
              'idBackContentType': idBackContentType,
              'selfieBase64': base64Encode(selfieBytes),
              'selfieContentType': selfieContentType,
            }),
          )
          .timeout(const Duration(seconds: 60));
    } catch (_) {
      throw ApiException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    if (res.statusCode == 200) return;
    final body = _decodeObject(res.body);
    throw ApiException(
      body['error'] as String? ??
          'Could not save your profile (server returned ${res.statusCode}).',
    );
  }

  /// Skips the identity (KYC) step during testing. The backend only allows
  /// it while its AUTO_APPROVE_KYC testing mode is on, and approves the
  /// account straight away so the user can use the whole app.
  static Future<void> skipProfile() async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/auth/profile/skip'),
            headers: _headers(authed: true),
            body: jsonEncode(const {}),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw ApiException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    if (res.statusCode == 200) return;
    final body = _decodeObject(res.body);
    throw ApiException(
      body['error'] as String? ??
          'Could not skip this step (server returned ${res.statusCode}).',
    );
  }

  /// The contact step after a new sign-up: name, mobile number and the
  /// customer's own email. When the email differs from the account's (for
  /// example Apple's hidden relay address), the backend sends a code to it
  /// and `emailConfirmed` is false until [confirmEmailChange] succeeds.
  static Future<Map<String, dynamic>> saveContact({
    required String firstName,
    required String lastName,
    required String phone,
    required String email,
  }) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/auth/contact'),
            headers: _headers(authed: true),
            body: jsonEncode({
              'firstName': firstName,
              'lastName': lastName,
              'phone': phone,
              'email': email,
            }),
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw ApiException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    final body = _decodeObject(res.body);
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not save your details.',
    );
  }

  /// Signs in (or silently registers) via a Telegram Mini App session.
  /// [initData] is the raw `Telegram.WebApp.initData` string — the backend
  /// re-verifies its signature, this call never trusts it client-side.
  /// True on success, null if the backend is unreachable.
  static Future<bool?> telegramLogin({required String initData}) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/telegram'),
            headers: _headers(),
            body: jsonEncode({'initData': initData}),
          )
          .timeout(_timeout);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 || res.statusCode == 201) {
        await _prefs.setString(_tokenKey, body['token'] as String);
        return true;
      }
      throw ApiException(body['error'] as String? ?? 'Telegram sign-in failed');
    } on ApiException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Sends a 4-digit sign-in code to an existing account's email.
  /// Returns true once sent, null if the backend is unreachable.
  static Future<bool?> requestLoginOtp({required String email}) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/login/request-otp'),
            headers: _headers(),
            body: jsonEncode({'email': email}),
          )
          .timeout(_timeout);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) return body['sent'] == true;
      // The backend reports email-delivery failures under `warning` (a
      // failed send isn't really a request "error") — check that first so
      // the real reason surfaces instead of a generic fallback message.
      throw ApiException(
        body['warning'] as String? ??
            body['error'] as String? ??
            'Could not send sign-in code',
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Exchanges an email sign-in code for a session; true on success,
  /// null if the backend is unreachable.
  static Future<bool?> verifyLoginOtp({
    required String email,
    required String code,
  }) async {
    try {
      final res = await http
          .post(
            Uri.parse('$baseUrl/auth/login/verify-otp'),
            headers: _headers(),
            body: jsonEncode({'email': email, 'code': code}),
          )
          .timeout(_timeout);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200) {
        await _prefs.setString(_tokenKey, body['token'] as String);
        return true;
      }
      throw ApiException(
        body['error'] as String? ?? 'Incorrect or expired code',
      );
    } on ApiException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  /// Custody summary: deposit address, on-chain ETH balance, live prices.
  static Future<Map<String, dynamic>?> walletSummary() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/wallet/summary'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Combined mobile-money + trading-cash + crypto wallet summary.
  static Future<Map<String, dynamic>?> hybridWallet() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/wallet/hybrid'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ── Real USDT / USDC through Fareenn's Binance account ─────────────────
  // Only reached in builds with STABLECOIN_FEATURES=true.

  /// Networks, fees and minimums for Deposit / Withdraw.
  static Future<Map<String, dynamic>> stablecoinChain() =>
      _authedGetJson('stablecoins/chain');

  /// Starts a deposit: returns the address and the EXACT amount to send.
  static Future<Map<String, dynamic>> stablecoinDeposit({
    required String asset,
    required String network,
    required double amount,
  }) async =>
      (await _authedPostJson('stablecoins/deposits', {
            'asset': asset,
            'network': network,
            'amount': amount,
          }))['deposit']
          as Map<String, dynamic>;

  static Future<List<dynamic>> stablecoinDeposits() async =>
      ((await _authedGetJson('stablecoins/deposits'))['deposits'] as List?) ??
      const [];

  static Future<Map<String, dynamic>> stablecoinWithdraw({
    required String asset,
    required String network,
    required String address,
    required double amount,
  }) async =>
      (await _authedPostJson('stablecoins/withdrawals', {
            'asset': asset,
            'network': network,
            'address': address,
            'amount': amount,
          }))['withdrawal']
          as Map<String, dynamic>;

  static Future<List<dynamic>> stablecoinWithdrawals() async =>
      ((await _authedGetJson('stablecoins/withdrawals'))['withdrawals']
          as List?) ??
      const [];

  // ── Digital banking ──────────────────────────────────────────────

  /// PUT / PATCH / DELETE with a JSON body (the helpers above only do
  /// GET and POST).
  static Future<Map<String, dynamic>> _authedSend(
    String method,
    String path, [
    Map<String, dynamic>? body,
  ]) async {
    http.Response res;
    try {
      final req = http.Request(method, Uri.parse('$baseUrl/$path'))
        ..headers.addAll(_headers(authed: true));
      if (body != null) req.body = jsonEncode(body);
      res = await http.Response.fromStream(
        await req.send().timeout(_timeout),
      );
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded =
        res.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200 || res.statusCode == 201) return decoded;
    throw ApiException(decoded['error'] as String? ?? 'Request failed');
  }

  static Future<Map<String, dynamic>> bankStatus() =>
      _authedGetJson('digital-banking/status');
  static Future<Map<String, dynamic>> bankEnroll() =>
      _authedPostJson('digital-banking/enroll', {'accept': true});
  static Future<Map<String, dynamic>> bankDashboard() =>
      _authedGetJson('digital-banking/dashboard');
  static Future<Map<String, dynamic>> bankPlan(int year) =>
      _authedGetJson('digital-banking/plan?year=$year');
  static Future<Map<String, dynamic>> bankAddPlanItem(
    Map<String, dynamic> item,
  ) => _authedPostJson('digital-banking/plan', item);
  static Future<Map<String, dynamic>> bankUpdatePlanItem(
    String id,
    Map<String, dynamic> changes,
  ) => _authedSend('PATCH', 'digital-banking/plan/$id', changes);
  static Future<Map<String, dynamic>> bankDeletePlanItem(String id) =>
      _authedSend('DELETE', 'digital-banking/plan/$id');
  static Future<Map<String, dynamic>> bankBudgets(String month) =>
      _authedGetJson('digital-banking/budgets?month=$month');
  static Future<Map<String, dynamic>> bankSetBudget(
    String category,
    double monthlyLimit,
    String month,
  ) => _authedSend('PUT', 'digital-banking/budgets', {
    'category': category,
    'monthlyLimit': monthlyLimit,
    'month': month,
  });
  static Future<Map<String, dynamic>> bankGoals() =>
      _authedGetJson('digital-banking/goals');
  static Future<Map<String, dynamic>> bankAddGoal(Map<String, dynamic> goal) =>
      _authedPostJson('digital-banking/goals', goal);
  static Future<Map<String, dynamic>> bankUpdateGoal(
    String id,
    Map<String, dynamic> changes,
  ) => _authedSend('PATCH', 'digital-banking/goals/$id', changes);
  static Future<Map<String, dynamic>> bankDeleteGoal(String id) =>
      _authedSend('DELETE', 'digital-banking/goals/$id');
  static Future<Map<String, dynamic>> bankLoanQuote(
    double amount,
    int termMonths,
  ) => _authedPostJson('digital-banking/loans/quote', {
    'amount': amount,
    'termMonths': termMonths,
  });
  static Future<Map<String, dynamic>> bankApplyLoan(Map<String, dynamic> body) =>
      _authedPostJson('digital-banking/loans', body);
  static Future<Map<String, dynamic>> bankLoans() =>
      _authedGetJson('digital-banking/loans');
  static Future<Map<String, dynamic>> bankLoan(String id) =>
      _authedGetJson('digital-banking/loans/$id');
  static Future<Map<String, dynamic>> bankCancelLoan(String id) =>
      _authedPostJson('digital-banking/loans/$id/cancel', {});
  static Future<Map<String, dynamic>> bankRepay(String id, double? amount) =>
      _authedPostJson('digital-banking/loans/$id/repay', {
        if (amount != null) 'amount': amount,
      });
  static Future<Map<String, dynamic>> bankItemProof(
    String loanId,
    String itemId, {
    bool admin = false,
  }) => _authedGetJson(
    'digital-banking/${admin ? 'admin/' : ''}loans/$loanId/items/$itemId/proof',
  );

  // Digital banking: setup, calendar, sub-accounts, cards, prepaid bills.
  static Future<Map<String, dynamic>> bankSetup() =>
      _authedGetJson('digital-banking/setup');
  static Future<Map<String, dynamic>> bankCalendar(String month) =>
      _authedGetJson('digital-banking/calendar?month=$month');
  static Future<Map<String, dynamic>> bankDue({int days = 60}) =>
      _authedGetJson('digital-banking/due?days=$days');
  static Future<Map<String, dynamic>> bankSubaccounts() =>
      _authedGetJson('digital-banking/subaccounts');
  static Future<Map<String, dynamic>> bankSubaccount(String id) =>
      _authedGetJson('digital-banking/subaccounts/$id');
  static Future<Map<String, dynamic>> bankOpenSubaccount(
    Map<String, dynamic> body,
  ) => _authedPostJson('digital-banking/subaccounts', body);
  static Future<Map<String, dynamic>> bankUpdateSubaccount(
    String id,
    Map<String, dynamic> body,
  ) => _authedSend('PATCH', 'digital-banking/subaccounts/$id', body);
  static Future<Map<String, dynamic>> bankMoveMoney(
    String id,
    String direction,
    num amount,
  ) => _authedPostJson('digital-banking/subaccounts/$id/move', {
    'direction': direction,
    'amount': amount,
  });
  static Future<Map<String, dynamic>> bankCloseSubaccount(String id) =>
      _authedPostJson('digital-banking/subaccounts/$id/close', {});
  static Future<Map<String, dynamic>> bankOrderCard(
    String subId,
    Map<String, dynamic> body,
  ) => _authedPostJson('digital-banking/subaccounts/$subId/cards', body);
  static Future<Map<String, dynamic>> bankCards() =>
      _authedGetJson('digital-banking/cards');
  static Future<Map<String, dynamic>> bankCancelCard(String id) =>
      _authedPostJson('digital-banking/cards/$id/cancel', {});
  static Future<Map<String, dynamic>> bankBills() =>
      _authedGetJson('digital-banking/bills');
  static Future<Map<String, dynamic>> bankBill(String id) =>
      _authedGetJson('digital-banking/bills/$id');
  static Future<Map<String, dynamic>> bankPrepayBill(
    Map<String, dynamic> body,
  ) => _authedPostJson('digital-banking/bills', body);
  static Future<Map<String, dynamic>> bankCancelBill(String id) =>
      _authedPostJson('digital-banking/bills/$id/cancel', {});
  static Future<Map<String, dynamic>> bankBillProof(
    String billId,
    String paymentId, {
    bool admin = false,
  }) => _authedGetJson(
    'digital-banking/${admin ? 'admin/' : ''}bills/$billId/payments/$paymentId/proof',
  );

  // Admin: digital banking prepaid bills and card orders.
  static Future<Map<String, dynamic>> adminBankBills({String? status}) =>
      _authedGetJson(
        'digital-banking/admin/bills${status == null ? '' : '?status=$status'}',
      );
  static Future<Map<String, dynamic>> adminBankBill(String id) =>
      _authedGetJson('digital-banking/admin/bills/$id');
  static Future<Map<String, dynamic>> adminBankPayBillMonth(
    String billId,
    String paymentId, {
    required String proofImage,
    String? reference,
  }) => _authedPostJson(
    'digital-banking/admin/bills/$billId/payments/$paymentId/paid',
    {'proofImage': proofImage, 'reference': reference},
  );
  static Future<Map<String, dynamic>> adminBankCards({String? status}) =>
      _authedGetJson(
        'digital-banking/admin/cards${status == null ? '' : '?status=$status'}',
      );
  static Future<Map<String, dynamic>> adminBankIssueCard(
    String id, {
    String? last4,
    String? note,
  }) => _authedPostJson('digital-banking/admin/cards/$id/issue', {
    'last4': last4,
    'note': note,
  });
  static Future<Map<String, dynamic>> adminBankRejectCard(
    String id,
    String reason,
  ) => _authedPostJson('digital-banking/admin/cards/$id/reject', {
    'reason': reason,
  });

  // Admin: digital banking loans.
  static Future<Map<String, dynamic>> adminBankLoans({String? status}) =>
      _authedGetJson(
        'digital-banking/admin/loans${status == null ? '' : '?status=$status'}',
      );
  static Future<Map<String, dynamic>> adminBankLoan(String id) =>
      _authedGetJson('digital-banking/admin/loans/$id');
  static Future<Map<String, dynamic>> adminBankApprove(String id, String note) =>
      _authedPostJson('digital-banking/admin/loans/$id/approve', {
        'note': note,
      });
  static Future<Map<String, dynamic>> adminBankReject(String id, String reason) =>
      _authedPostJson('digital-banking/admin/loans/$id/reject', {
        'reason': reason,
      });
  static Future<Map<String, dynamic>> adminBankPayItem(
    String loanId,
    String itemId, {
    String? proofImage,
    String? reference,
  }) => _authedPostJson('digital-banking/admin/loans/$loanId/items/$itemId/paid', {
    if (proofImage != null) 'proofImage': proofImage,
    if (reference != null && reference.isNotEmpty) 'reference': reference,
  });
  static Future<Map<String, dynamic>> adminBankSettings(
    Map<String, dynamic> body,
  ) => _authedPostJson('digital-banking/admin/settings', body);

  // Admin: USDT / USDC.
  static Future<Map<String, dynamic>> adminStablecoins() =>
      _authedGetJson('admin/stablecoins');
  static Future<Map<String, dynamic>> adminStablecoinSettings(
    Map<String, dynamic> body,
  ) => _authedPostJson('admin/stablecoins/settings', body);
  static Future<Map<String, dynamic>> adminStablecoinQueue() =>
      _authedGetJson('admin/stablecoins/queue');
  static Future<Map<String, dynamic>> adminStablecoinHolders() =>
      _authedGetJson('admin/stablecoins/holders');
  static Future<Map<String, dynamic>> adminApproveStablecoinWithdrawal(
    String id,
  ) => _authedPostJson('admin/stablecoins/withdrawals/$id/approve', {});
  static Future<Map<String, dynamic>> adminRejectStablecoinWithdrawal(
    String id,
    String reason,
  ) => _authedPostJson('admin/stablecoins/withdrawals/$id/reject', {
    'reason': reason,
  });
  static Future<Map<String, dynamic>> adminCreditStablecoinDeposit(
    String id,
    String walletId,
  ) => _authedPostJson('admin/stablecoins/deposits/$id/credit', {
    'walletId': walletId,
  });

  /// Converts between the user's own USD and KES wallets at the fixed rate.
  /// Returns the response body (from/to/amount/convertedAmount/kesPerUsd) or
  /// throws [ApiException] with the backend's error message.
  static Future<Map<String, dynamic>> convert({
    required String from,
    required String to,
    required double amount,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/wallet/convert'),
          headers: _headers(authed: true),
          body: jsonEncode({'from': from, 'to': to, 'amount': amount}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200) {
      throw ApiException(body['error'] as String? ?? 'Conversion failed');
    }
    return body;
  }

  /// Real virtual bank account (account number/name/status); auto-created
  /// on the backend the first time it's requested.
  static Future<Map<String, dynamic>?> bankAccount() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/banking/account'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Current authenticated profile and compliance state.
  static Future<Map<String, dynamic>?> me() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/auth/me'), headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Real Fareenn user-to-user transfer.
  static Future<Map<String, dynamic>> createP2pTransfer({
    required String recipient,
    required String currency,
    required double amount,
    String? memo,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/transfers'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'recipient': recipient,
            'currency': currency.toUpperCase(),
            'amount': amount,
            if (memo != null && memo.isNotEmpty) 'memo': memo,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Transfer failed');
  }

  /// Real ledger history from the backend.
  static Future<List<dynamic>?> ledgerTransactions() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/ledger'), headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Submit a mobile-money deposit reference for admin approval.
  static Future<Map<String, dynamic>?> submitMobileMoneyDeposit({
    required String rail,
    required double amountKes,
    required String reference,
    String? phone,
  }) async {
    if (!hasSession) return null;
    final res = await http
        .post(
          Uri.parse('$baseUrl/mobile-money/deposits'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'rail': rail,
            'amountKes': amountKes,
            'reference': reference,
            if (phone != null) 'phone': phone,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 202) return body;
    throw ApiException(body['error'] as String? ?? 'Deposit request failed');
  }

  /// The fee (in percent) added on top of every gateway top-up, as the
  /// backend charges it. Falls back to 5 if the backend can't be reached.
  static Future<double> topUpFeePercent() async {
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/payments/gateways'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return 5;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return (body['feePercent'] as num?)?.toDouble() ?? 5;
    } catch (_) {
      return 5;
    }
  }

  /// Starts a payment gateway top-up and credits the wallet after verification.
  /// In backend sandbox mode, this returns an already-credited top-up.
  static Future<Map<String, dynamic>?> createTopUp({
    required String gateway,
    required String currency,
    required double amount,
    String? phone,
    String? into,
  }) async {
    if (!hasSession) return null;
    final res = await http
        .post(
          Uri.parse('$baseUrl/payments/topups'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'gateway': gateway,
            'currency': currency,
            'amount': amount,
            if (AuthService.storedEmail != null)
              'email': AuthService.storedEmail,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            if (into != null) 'into': into,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Top-up failed');
  }

  /// Verify a payment gateway top-up after an external checkout completes.
  static Future<Map<String, dynamic>?> verifyTopUp({
    required String gateway,
    required String reference,
  }) async {
    if (!hasSession) return null;
    final res = await http
        .post(
          Uri.parse('$baseUrl/payments/topups/verify'),
          headers: _headers(authed: true),
          body: jsonEncode({'gateway': gateway, 'reference': reference}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Top-up verification failed',
    );
  }

  /// Who a Wallet ID (0001), email or phone belongs to: { fullName,
  /// walletId }. Throws [ApiException] with "No Fareenn account found" etc.
  static Future<Map<String, dynamic>> lookupRecipient(String query) async {
    final res = await http
        .get(
          Uri.parse(
            '$baseUrl/transfers/recipient',
          ).replace(queryParameters: {'q': query}),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not find that account');
  }

  /// Send to a Waafi (+252) or M-Pesa number. The amount is held at once
  /// and paid by Fareenn by hand; returns { movement, message }.
  static Future<Map<String, dynamic>> sendToMobile({
    required String rail, // 'Waafi' or 'M-Pesa'
    required String sourceCurrency, // 'USD' or 'KES'
    required double amount,
    required String phone,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/mobile-money/payouts'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'rail': rail,
            'sourceCurrency': sourceCurrency,
            'amount': amount,
            'phone': phone,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 202) return body;
    throw ApiException(body['error'] as String? ?? 'Could not send');
  }

  /// Admin: customers' Waafi / M-Pesa sends to pay by hand.
  /// status: PENDING_PAYOUT (default), PAID or CANCELLED.
  static Future<Map<String, dynamic>> adminPayouts({
    String status = 'PENDING_PAYOUT',
  }) async {
    final res = await http
        .get(
          Uri.parse(
            '$baseUrl/admin/payouts',
          ).replace(queryParameters: {'status': status}),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not load payouts');
  }

  /// Admin: mark a payout paid, with the payment reference and/or a
  /// screenshot (base64). The customer is notified.
  static Future<void> adminMarkPayoutPaid(
    String id, {
    String? note,
    String? proofBase64,
    String? proofContentType,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/payouts/$id/paid'),
          headers: _headers(authed: true),
          body: jsonEncode({
            if (note != null && note.isNotEmpty) 'note': note,
            if (proofBase64 != null) 'proofBase64': proofBase64,
            if (proofContentType != null) 'proofContentType': proofContentType,
          }),
        )
        .timeout(const Duration(seconds: 60));
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not mark as paid');
  }

  /// Admin: cancel a payout and refund the customer's wallet.
  static Future<void> adminCancelPayout(String id, {String? note}) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/payouts/$id/cancel'),
          headers: _headers(authed: true),
          body: jsonEncode({if (note != null && note.isNotEmpty) 'note': note}),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not cancel');
  }

  /// URL of a payout's payment screenshot; load it with [authHeaders].
  static String adminPayoutProofUrl(String id) =>
      '$baseUrl/admin/payouts/$id/proof';

  /// Queue a mobile-money payout; backend immediately holds the source
  /// balance. [amount] is always in [sourceCurrency] (KES or USD) — never
  /// pre-converted here. The backend alone derives the KES amount that
  /// actually lands on M-Pesa, using its own exchange rate; converting on
  /// the client first and having the backend convert back to check the
  /// balance would risk the two rates drifting out of sync (e.g. after a
  /// rate change) and rejecting a genuinely sufficient balance.
  static Future<Map<String, dynamic>?> submitMobileMoneyWithdrawal({
    required String rail,
    required double amount,
    String? phone,
    String? tillNumber,
    String sourceCurrency = 'KES',
    String? fxOfferId,
  }) async {
    if (!hasSession) return null;
    final res = await http
        .post(
          Uri.parse('$baseUrl/mobile-money/withdrawals'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'rail': rail,
            'amount': amount,
            if (phone != null) 'phone': phone,
            if (tillNumber != null) 'tillNumber': tillNumber,
            'sourceCurrency': sourceCurrency,
            if (fxOfferId != null) 'fxOfferId': fxOfferId,
          }),
        )
        // Longer than the default _timeout: an M-Pesa payout makes two
        // sequential Paystack calls server-side (create recipient, then
        // initiate transfer) before it can respond — the 25s default was
        // timing out on the client even when the withdrawal had actually
        // gone through on the backend, showing a false "could not reach
        // the transfer service" for a transaction that actually succeeded.
        .timeout(const Duration(seconds: 55));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 202) return body;
    throw ApiException(body['error'] as String? ?? 'Withdrawal request failed');
  }

  /// On-chain withdrawal. Returns tx hash.
  static Future<String> withdraw({
    required String toAddress,
    required double amountEth,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/wallet/withdraw'),
          headers: _headers(authed: true),
          body: jsonEncode({'toAddress': toAddress, 'amountEth': amountEth}),
        )
        .timeout(const Duration(seconds: 30));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body['txHash'] as String;
    throw ApiException(body['error'] as String? ?? 'Withdrawal failed');
  }

  /// Verifies the OTP on the backend (marks phone_verified in Postgres).
  static Future<void> verifyPhone(String code) async {
    if (!hasSession) return;
    try {
      await http
          .post(
            Uri.parse('$baseUrl/auth/verify-phone'),
            headers: _headers(authed: true),
            body: jsonEncode({'code': code}),
          )
          .timeout(_timeout);
    } catch (_) {
      /* offline — sandbox mode */
    }
  }

  /// Sends a 4-digit verification code to the user's email.
  static Future<bool> requestEmailOtp() async {
    if (!hasSession) return false;
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/request-email-otp'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body['sent'] == true;
    throw ApiException(
      body['warning'] as String? ??
          body['error'] as String? ??
          'Email code request failed',
    );
  }

  /// Verifies the 4-digit email OTP.
  static Future<bool> verifyEmail(String code) async {
    if (!hasSession) return false;
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/verify-email'),
          headers: _headers(authed: true),
          body: jsonEncode({'code': code}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body['verified'] == true;
    throw ApiException(body['error'] as String? ?? 'Email verification failed');
  }

  /// Submits an in-app account deletion request (App Store Guideline
  /// 5.1.1(v)) — the backend blocks future sign-in immediately.
  static Future<void> deleteAccount() async {
    if (!hasSession) return;
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/delete-account'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Account deletion failed');
  }

  /// Records a logout event for the admin sessions dashboard — best-effort,
  /// same pattern as [submitKyc]. Doesn't revoke the JWT (no server-side
  /// token blocklist exists); [AuthService.signOut] discarding the token
  /// locally is what actually ends the session. Call this before that so
  /// there's still a valid Authorization header to send it with.
  static Future<void> logout() async {
    if (!hasSession) return;
    try {
      await http
          .post(
            Uri.parse('$baseUrl/auth/logout'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
    } catch (_) {
      /* offline — local sign-out still proceeds */
    }
  }

  /// KYC approval on the backend (raises tier to Full KYC).
  static Future<void> submitKyc() async {
    if (!hasSession) return;
    try {
      await http
          .post(Uri.parse('$baseUrl/auth/kyc'), headers: _headers(authed: true))
          .timeout(_timeout);
    } catch (_) {
      /* offline — sandbox mode */
    }
  }

  // ── Trading (real market data; testnet/internal execution) ─────

  /// Live market prices from the exchange. Null when backend offline.
  static Future<Map<String, dynamic>?> market() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/trade/market'))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// USD funding balance + custody holdings valued at live prices.
  static Future<Map<String, dynamic>?> tradeBalances() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/trade/balances'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Market order. side: 'buy' | 'sell'. Returns fill details.
  static Future<Map<String, dynamic>> trade({
    required String side,
    required String asset,
    required double usdAmount,
    String quoteCurrency = 'USD',
  }) async {
    final normalizedQuoteCurrency = quoteCurrency.toUpperCase();
    final res = await http
        .post(
          Uri.parse('$baseUrl/trade/$side'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'asset': asset,
            'quoteCurrency': normalizedQuoteCurrency,
            if (normalizedQuoteCurrency == 'KES')
              'kesAmount': usdAmount
            else
              'usdAmount': usdAmount,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Order failed');
  }

  // ── Merchant ─────────────────────────────────────────────────────

  /// Registers a business under the current user — till number doubles as
  /// the merchant number / business account for receiving payments.
  static Future<Map<String, dynamic>> registerMerchant({
    required String name,
    String? businessType,
    String? phone,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/merchants'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'name': name,
            if (businessType != null && businessType.isNotEmpty)
              'businessType': businessType,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(
      body['error'] as String? ?? 'Merchant registration failed',
    );
  }

  /// The current user's registered businesses (usually zero or one).
  static Future<List<dynamic>?> myMerchants() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/merchants/me'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Recent payments a merchant has received (the till's transaction feed).
  static Future<List<dynamic>?> merchantPayments(String merchantId) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/merchants/$merchantId/payments'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Looks up a merchant's public name/status by till number, so a payer
  /// sees who they're about to pay before entering an amount.
  static Future<Map<String, dynamic>?> merchantByTill(String tillNumber) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/merchants/by-till/$tillNumber'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Pays a merchant directly by till number — the QR-scan-to-pay flow.
  static Future<Map<String, dynamic>> payMerchantTill({
    required String tillNumber,
    required String currency,
    required double amount,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/merchants/pay/$tillNumber'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'currency': currency.toUpperCase(),
            'amount': amount,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Payment failed');
  }

  // ── Fareenn tap cards (NFC) ───────────────────────────────────────

  static Future<Map<String, dynamic>> _nfcPost(
    String path,
    Map<String, dynamic> body, {
    int ok = 200,
  }) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/cards/nfc/$path'),
            headers: _headers(authed: true),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded =
        res.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == ok || res.statusCode == 200) return decoded;
    throw ApiException(
      decoded['error'] as String? ?? 'Request failed',
      code: decoded['code'] as String?,
      data: decoded,
    );
  }

  /// A fresh token + card URL to write onto a blank card.
  static Future<Map<String, dynamic>> nfcPrepare() =>
      _nfcPost('prepare', const {});

  static Future<Map<String, dynamic>> nfcLink({
    required String uid,
    required String token,
    required String pin,
  }) async =>
      (await _nfcPost('link', {
            'uid': uid,
            'token': token,
            'pin': pin,
          }, ok: 201))['card']
          as Map<String, dynamic>;

  static Future<List<Map<String, dynamic>>> nfcMyCards() async {
    http.Response res;
    try {
      res = await http
          .get(
            Uri.parse('$baseUrl/cards/nfc/mine'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 200)
      throw ApiException(decoded['error'] as String? ?? 'Could not load cards');
    return (decoded['cards'] as List).cast<Map<String, dynamic>>();
  }

  static Future<void> nfcFreeze(String cardId, bool frozen) =>
      _nfcPost('$cardId/freeze', {'frozen': frozen});

  static Future<void> nfcBlock(String cardId) =>
      _nfcPost('$cardId/block', const {});

  /// Full card number, expiry and CVC, after the cardholder's PIN.
  static Future<Map<String, dynamic>> nfcReveal(String cardId, String pin) =>
      _nfcPost('$cardId/reveal', {'pin': pin});

  /// Merchant side: who owns the tapped card (first name + initial).
  /// `token` is null for a card recognised by its serial number only.
  static Future<Map<String, dynamic>> nfcLookup({
    required String merchantId,
    required String uid,
    String? token,
  }) => _nfcPost('lookup', {
    'merchantId': merchantId,
    'uid': uid,
    if (token != null) 'token': token,
  });

  /// Merchant side: charges the tapped card. A serial-only card (no Fareenn
  /// link on it) first fails with code PIN_REQUIRED; retry with the PIN.
  static Future<Map<String, dynamic>> nfcCharge({
    required String merchantId,
    required String uid,
    String? token,
    required double amount,
    required String currency,
    String? pin,
  }) async =>
      (await _nfcPost('charge', {
            'merchantId': merchantId,
            'uid': uid,
            if (token != null) 'token': token,
            'amount': amount,
            'currency': currency,
            if (pin != null) 'pin': pin,
          }, ok: 201))['receipt']
          as Map<String, dynamic>;

  /// Full e-receipt for one card payment (cardholder or merchant only).
  static Future<Map<String, dynamic>> nfcReceipt(String id) async =>
      (await _authedGetJson('cards/nfc/receipts/$id'))['receipt']
          as Map<String, dynamic>;

  // ── Phone-to-phone tap to pay (NFC) ───────────────────────────────

  static Future<Map<String, dynamic>> _tapPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/cards/tap/$path'),
            headers: _headers(authed: true),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded =
        res.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200 || res.statusCode == 201) return decoded;
    throw ApiException(
      decoded['error'] as String? ?? 'Request failed',
      code: decoded['code'] as String?,
      data: decoded,
    );
  }

  /// Merchant: opens a tap session ({id, code, amount, currency, status,
  /// expiresAt}). The phone then answers NFC with the code (TapHceService).
  static Future<Map<String, dynamic>> tapStartSession({
    required String merchantId,
    required double amount,
    required String currency,
  }) async =>
      (await _tapPost('sessions', {
            'merchantId': merchantId,
            'amount': amount,
            'currency': currency,
          }))['session']
          as Map<String, dynamic>;

  /// Merchant: the session's status (WAITING, PAID, CANCELLED, EXPIRED);
  /// a PAID session carries the receipt.
  static Future<Map<String, dynamic>> tapSessionStatus(String id) async =>
      (await _authedGetJson('cards/tap/sessions/$id'))['session']
          as Map<String, dynamic>;

  static Future<void> tapCancel(String id) =>
      _tapPost('sessions/$id/cancel', const {});

  /// Customer: who is asking and how much ({merchant, amount, currency,
  /// expiresAt}) for the merchant phone just tapped, before paying.
  static Future<Map<String, dynamic>> tapLookup(String code) async =>
      (await _authedGetJson('cards/tap/code/$code'))['request']
          as Map<String, dynamic>;

  /// Customer: pays the merchant session read over NFC from their Fareenn
  /// wallet. With [amount]/[currency] (what the app showed), the server
  /// refuses a request that no longer matches. Returns the receipt.
  static Future<Map<String, dynamic>> tapPay(
    String code, {
    double? amount,
    String? currency,
  }) async =>
      (await _tapPost('pay', {
            'code': code,
            if (amount != null) 'amount': amount,
            if (currency != null) 'currency': currency,
          }))['receipt']
          as Map<String, dynamic>;

  // ── In-app notification inbox ─────────────────────────────────────

  /// { unread: {notifications, messages}, notifications: [...] }
  static Future<Map<String, dynamic>> notifications() =>
      _authedGetJson('social/notifications');

  /// Badge counts: { notifications, messages }.
  static Future<Map<String, dynamic>> unreadCounts() =>
      _authedGetJson('social/unread');

  /// Marks the given notification ids — or all, when [ids] is null — as read.
  static Future<void> markNotificationsRead([List<String>? ids]) async {
    try {
      await http
          .post(
            Uri.parse('$baseUrl/social/notifications/read'),
            headers: _headers(authed: true),
            body: jsonEncode({if (ids != null) 'ids': ids}),
          )
          .timeout(_timeout);
    } catch (_) {
      // Read state is cosmetic; never surface an error for it.
    }
  }

  // ── Business & Agent accounts (separate from the personal wallet) ─

  static Future<Map<String, dynamic>> _authedPostJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/$path'),
            headers: _headers(authed: true),
            body: jsonEncode(body),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded =
        res.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200 || res.statusCode == 201) return decoded;
    throw ApiException(
      decoded['error'] as String? ?? 'Request failed',
      code: decoded['code'] as String?,
      data: decoded,
    );
  }

  /// Business account → owner's wallet.
  static Future<Map<String, dynamic>> merchantToWallet(
    String merchantId, {
    required double amount,
    required String currency,
  }) => _authedPostJson('merchants/$merchantId/to-wallet', {
    'amount': amount,
    'currency': currency,
  });

  /// { agentId, businessName, float: {USD, KES}, commissionUsd, moves }
  static Future<Map<String, dynamic>> agentAccount() =>
      _authedGetJson('agents/account');

  /// Wallet → Agent float.
  static Future<Map<String, dynamic>> agentTopUp({
    required double amount,
    required String currency,
  }) => _authedPostJson('agents/account/top-up', {
    'amount': amount,
    'currency': currency,
  });

  /// Agent float (or commission, USD) → wallet.
  static Future<Map<String, dynamic>> agentToWallet({
    required double amount,
    required String currency,
    bool fromCommission = false,
  }) => _authedPostJson('agents/account/to-wallet', {
    'amount': amount,
    'currency': currency,
    if (fromCommission) 'from': 'commission',
  });

  /// Super-admin: Fareenn funds an agent's float.
  static Future<Map<String, dynamic>> adminFundAgentFloat(
    String agentId, {
    required double amount,
    required String currency,
    String? note,
  }) => _authedPostJson('admin/agents/$agentId/fund-float', {
    'amount': amount,
    'currency': currency,
    if (note != null) 'note': note,
  });

  // ── Direct messages ───────────────────────────────────────────────

  /// Latest message per person: [{ user, lastBody, lastAt, lastFromMe, unread }].
  static Future<List<Map<String, dynamic>>> conversations() async {
    http.Response res;
    try {
      res = await http
          .get(
            Uri.parse('$baseUrl/social/conversations'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded = jsonDecode(res.body);
    if (res.statusCode != 200)
      throw ApiException(
        (decoded as Map)['error'] as String? ?? 'Could not load messages',
      );
    return (decoded as List).cast<Map<String, dynamic>>();
  }

  // ── Chat safety: block & report ──

  static Future<void> blockUser(String who) =>
      _authedPostJson('social/block/${Uri.encodeComponent(who)}', const {});

  static Future<void> unblockUser(String who) async {
    try {
      final res = await http
          .delete(
            Uri.parse('$baseUrl/social/block/${Uri.encodeComponent(who)}'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) throw ApiException('Could not unblock');
    } on ApiException {
      rethrow;
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
  }

  /// [reason]: spam, scam, harassment, inappropriate or other.
  static Future<void> reportUser(
    String who, {
    required String reason,
    String? details,
    bool block = false,
  }) =>
      _authedPostJson('social/report', {
        'who': who,
        'reason': reason,
        if (details != null && details.trim().isNotEmpty) 'details': details.trim(),
        'block': block,
      });

  // ── Push notification device tokens ──

  static Future<void> registerPushToken(String token, String platform) async {
    if (!hasSession) return;
    try {
      await _authedPostJson('social/push-token', {
        'token': token,
        'platform': platform,
      });
    } catch (_) {/* best-effort; retried on next launch */}
  }

  static Future<void> unregisterPushToken(String token) async {
    if (!hasSession) return;
    try {
      await http
          .delete(
            Uri.parse('$baseUrl/social/push-token'),
            headers: _headers(authed: true),
            body: jsonEncode({'token': token}),
          )
          .timeout(_timeout);
    } catch (_) {}
  }

  /// Thread with one person (user id or any identifier); marks it read.
  static Future<Map<String, dynamic>> messageThread(String who) =>
      _authedGetJson('social/messages/${Uri.encodeComponent(who)}');

  /// Sends a message to a user id, email, phone, @username or Fareenn ID.
  static Future<Map<String, dynamic>> sendMessage(
    String to,
    String body,
  ) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/social/messages'),
            headers: _headers(authed: true),
            body: jsonEncode({'to': to, 'body': body}),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode != 201)
      throw ApiException(decoded['error'] as String? ?? 'Message not sent');
    return decoded['message'] as Map<String, dynamic>;
  }

  /// Signed-in request headers, for services that open their own requests
  /// (e.g. the real-time notification stream).
  static Map<String, String> get authHeaders => _headers(authed: true);

  static Future<Map<String, dynamic>> _authedGetJson(String path) async {
    http.Response res;
    try {
      res = await http
          .get(Uri.parse('$baseUrl/$path'), headers: _headers(authed: true))
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach the Fareenn server. Check your connection and try again.",
      );
    }
    final decoded =
        res.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return decoded;
    throw ApiException(
      decoded['error'] as String? ?? 'Request failed',
      code: decoded['code'] as String?,
      data: decoded,
    );
  }

  // ── Agent ────────────────────────────────────────────────────────

  /// Registers the current user as a Fareenn agent. Sits PENDING_REVIEW
  /// until a location-matched sponsor or admin approves it.
  static Future<Map<String, dynamic>> registerAgent({
    required String businessName,
    required String countryCode,
    String? phone,
    String? region,
    String? city,
    bool wantsProvideKes = true,
    bool wantsProvideUsd = false,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'businessName': businessName,
            'countryCode': countryCode,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            if (region != null && region.isNotEmpty) 'region': region,
            if (city != null && city.isNotEmpty) 'city': city,
            'wantsProvideKes': wantsProvideKes,
            'wantsProvideUsd': wantsProvideUsd,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Agent registration failed');
  }

  /// The current user's agent profile (null if not an agent).
  static Future<Map<String, dynamic>?> myAgent() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/agents/me'), headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      return body['agent'] as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  /// The agent's commission history.
  static Future<List<dynamic>?> agentCommissions() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/agents/commissions'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Recruits a subordinate into the agent hierarchy: a Super Agent recruits
  /// an Agent, an Agent recruits a Sub-Agent (Safaricom-style aggregation).
  static Future<Map<String, dynamic>> recruitSubordinate({
    required String identifier,
    required String businessName,
    String? phone,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/recruit'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'identifier': identifier,
            'businessName': businessName,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Could not recruit');
  }

  /// The agent's own recruited network (their direct Agents/Sub-Agents) plus
  /// total override commission earned from them.
  static Future<Map<String, dynamic>?> agentNetwork() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/agents/network'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Agent-assisted cash-in: the agent hands the customer cash and the
  /// system credits their wallet, paying the agent a commission.
  static Future<Map<String, dynamic>> agentAssistedDeposit({
    required String customer,
    required String currency,
    required double amount,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/deposits'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'customer': customer,
            'currency': currency.toUpperCase(),
            'amount': amount,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Deposit failed');
  }

  /// Agent-assisted cash-out: the system debits the customer's wallet and
  /// the agent hands over cash, earning a commission.
  static Future<Map<String, dynamic>> agentAssistedWithdrawal({
    required String customer,
    required String currency,
    required double amount,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/withdrawals'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'customer': customer,
            'currency': currency.toUpperCase(),
            'amount': amount,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Withdrawal failed');
  }

  // ── Admin: agents & merchants ──────────────────────────────────

  /// All agents (optionally filtered by status: PENDING, ACTIVE, SUSPENDED).
  static Future<List<dynamic>?> adminAgents({
    String? status,
    String? tier,
  }) async {
    if (!hasSession) return null;
    try {
      final query = <String, String>{
        if (status != null && status.isNotEmpty) 'status': status,
        if (tier != null && tier.isNotEmpty) 'tier': tier,
      };
      final uri = Uri.parse(
        '$baseUrl/admin/agents',
      ).replace(queryParameters: query.isEmpty ? null : query);
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Admin directly onboards an existing user as a pre-approved agent.
  /// [tier] is 'AGENT' (default) or 'SUPER_AGENT'; [parentAgentId] attaches
  /// an Agent under an existing Super Agent.
  static Future<Map<String, dynamic>> adminCreateAgent({
    required String identifier,
    required String businessName,
    String? phone,
    String tier = 'AGENT',
    String? parentAgentId,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/agents'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'identifier': identifier,
            'businessName': businessName,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
            'tier': tier,
            if (parentAgentId != null && parentAgentId.isNotEmpty)
              'parentAgentId': parentAgentId,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Could not create agent');
  }

  /// Admin promotes/re-parents an existing agent (e.g. Agent -> Super Agent).
  static Future<Map<String, dynamic>> adminSetAgentTier(
    String id, {
    required String tier,
    String? parentAgentId,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/agents/$id/tier'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'tier': tier,
            if (parentAgentId != null && parentAgentId.isNotEmpty)
              'parentAgentId': parentAgentId,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not update tier');
  }

  /// Approves a pending agent. Omit [canProvideKes]/[canProvideUsd] to grant
  /// exactly what the applicant requested; pass either to override.
  static Future<Map<String, dynamic>> adminApproveAgent(
    String id, {
    bool? canProvideKes,
    bool? canProvideUsd,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/agents/$id/approve'),
          headers: _headers(authed: true),
          body: jsonEncode({
            if (canProvideKes != null) 'canProvideKes': canProvideKes,
            if (canProvideUsd != null) 'canProvideUsd': canProvideUsd,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not approve agent');
  }

  /// Grants or revokes a specific product on an already-reviewed agent
  /// without re-running the whole approval flow. Omit a field to leave it
  /// unchanged.
  static Future<Map<String, dynamic>> adminSetAgentCapabilities(
    String id, {
    bool? canProvideKes,
    bool? canProvideUsd,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/agents/$id/capabilities'),
          headers: _headers(authed: true),
          body: jsonEncode({
            if (canProvideKes != null) 'canProvideKes': canProvideKes,
            if (canProvideUsd != null) 'canProvideUsd': canProvideUsd,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not update products');
  }

  static Future<Map<String, dynamic>> adminDeactivateAgent(String id) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/agents/$id/deactivate'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not deactivate agent',
    );
  }

  static Future<List<dynamic>?> adminAgentCommissions(String agentId) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/admin/agents/$agentId/commissions'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Commission liability across all agents, sorted by balance descending.
  static Future<Map<String, dynamic>?> adminCommissionSummary() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/admin/commissions/summary'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Total custodial balance held platform-wide, broken down by
  /// customers/agents/merchants (see backend routes/admin.js GET
  /// /platform-balance for the exact math).
  static Future<Map<String, dynamic>?> adminPlatformBalance() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/admin/platform-balance'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// All merchants (optionally filtered by status: PENDING, ACTIVE, SUSPENDED).
  static Future<List<dynamic>?> adminMerchants({String? status}) async {
    if (!hasSession) return null;
    try {
      final uri = Uri.parse('$baseUrl/admin/merchants').replace(
        queryParameters:
            (status != null && status.isNotEmpty) ? {'status': status} : null,
      );
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Admin directly onboards an existing user as a pre-approved merchant.
  static Future<Map<String, dynamic>> adminCreateMerchant({
    required String identifier,
    required String name,
    String? businessType,
    String? phone,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/merchants'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'identifier': identifier,
            'name': name,
            if (businessType != null && businessType.isNotEmpty)
              'businessType': businessType,
            if (phone != null && phone.isNotEmpty) 'phone': phone,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Could not create merchant');
  }

  static Future<Map<String, dynamic>> adminApproveMerchant(String id) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/merchants/$id/approve'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not approve merchant',
    );
  }

  static Future<Map<String, dynamic>> adminDeactivateMerchant(String id) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/admin/merchants/$id/deactivate'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not deactivate merchant',
    );
  }

  // ── P2P: agent-mediated crypto buys (Binance-P2P style) ────────

  /// Active agents a customer can buy crypto from.
  static Future<List<dynamic>?> p2pAgents() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/p2p/agents'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Opens a buy order against a chosen agent's float.
  static Future<Map<String, dynamic>> createP2pOrder({
    required String agentId,
    required String asset,
    required double cryptoAmount,
    required String fiatCurrency,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/p2p/orders'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'agentId': agentId,
            'asset': asset.toUpperCase(),
            'cryptoAmount': cryptoAmount,
            'fiatCurrency': fiatCurrency.toUpperCase(),
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Could not create order');
  }

  /// The customer's own P2P order history.
  static Future<List<dynamic>?> myP2pOrders() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/p2p/orders/mine'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// A single order's detail (customer or assigned agent may view it).
  static Future<Map<String, dynamic>?> p2pOrder(String orderId) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/p2p/orders/$orderId'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Uploads a payment screenshot (data URL) as proof of the mobile-money payment.
  static Future<Map<String, dynamic>> uploadP2pProof({
    required String orderId,
    required String proofImageDataUrl,
    String? reference,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/p2p/orders/$orderId/proof'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'proofImage': proofImageDataUrl,
            if (reference != null && reference.isNotEmpty)
              'reference': reference,
          }),
        )
        .timeout(const Duration(seconds: 40));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not upload proof');
  }

  static Future<Map<String, dynamic>> cancelP2pOrder(String orderId) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/p2p/orders/$orderId/cancel'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not cancel order');
  }

  /// Orders assigned to the caller's agent profile, optionally filtered by status.
  static Future<List<dynamic>?> assignedP2pOrders({String? status}) async {
    if (!hasSession) return null;
    try {
      final uri = Uri.parse('$baseUrl/p2p/orders/assigned').replace(
        queryParameters:
            (status != null && status.isNotEmpty) ? {'status': status} : null,
      );
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> confirmP2pOrder(String orderId) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/p2p/orders/$orderId/confirm'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not release the order',
    );
  }

  static Future<Map<String, dynamic>> rejectP2pOrder(
    String orderId, {
    String? note,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/p2p/orders/$orderId/reject'),
          headers: _headers(authed: true),
          body: jsonEncode({if (note != null && note.isNotEmpty) 'note': note}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not reject order');
  }

  // ── M-Pesa/Till FX marketplace ──────────────────────────────────

  /// Customer-facing: live agent rate offers, sorted best-for-the-customer
  /// first. Pass [amountUsd] to filter to offers whose min/max cover it.
  static Future<Map<String, dynamic>?> fxOffers({double? amountUsd}) async {
    if (!hasSession) return null;
    try {
      final uri = Uri.parse('$baseUrl/mobile-money/fx-offers').replace(
        queryParameters:
            amountUsd != null ? {'amountUsd': amountUsd.toString()} : null,
      );
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Agent-facing: the calling agent's own current rate offers, keyed by
  /// direction ('AGENT_PROVIDES_KES' / 'AGENT_PROVIDES_USD'), null where unset.
  static Future<Map<String, dynamic>?> myFxOffer() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/agents/fx-offer'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      final body = jsonDecode(res.body);
      return body == null ? null : body as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Agent-facing: set/update the calling agent's live rate for one direction.
  static Future<Map<String, dynamic>> setFxOffer({
    required String direction,
    required double rateKesPerUsd,
    required double minUsd,
    required double maxUsd,
    bool active = true,
  }) async {
    final res = await http
        .put(
          Uri.parse('$baseUrl/agents/fx-offer'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'direction': direction,
            'rateKesPerUsd': rateKesPerUsd,
            'minUsd': minUsd,
            'maxUsd': maxUsd,
            'active': active,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not set your rate');
  }

  /// Orders currently assigned to the calling agent (awaiting accept, or
  /// already accepted and being fulfilled).
  static Future<List<dynamic>?> mobileMoneyQueue() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/agents/mobile-money-queue'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<void> acceptMobileMoneyPayout(String movementId) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/mobile-money-queue/$movementId/accept'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(
      body['error'] as String? ?? 'Could not accept this payout',
    );
  }

  static Future<void> declineMobileMoneyPayout(String movementId) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/mobile-money-queue/$movementId/decline'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(
      body['error'] as String? ?? 'Could not decline this payout',
    );
  }

  static Future<void> completeMobileMoneyPayout(
    String movementId, {
    required String reference,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/agents/mobile-money-queue/$movementId/complete'),
          headers: _headers(authed: true),
          body: jsonEncode({'reference': reference}),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(
      body['error'] as String? ?? 'Could not complete this payout',
    );
  }

  // ── USD top-up marketplace (agent provides USD, customer pays KES) ──

  /// Customer-facing: live agent USD-sell offers, cheapest first.
  static Future<Map<String, dynamic>?> usdTopupOffers({
    double? amountUsd,
  }) async {
    if (!hasSession) return null;
    try {
      final uri = Uri.parse('$baseUrl/usd-topup/offers').replace(
        queryParameters:
            amountUsd != null ? {'amountUsd': amountUsd.toString()} : null,
      );
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Opens a USD top-up order against a chosen agent's rate.
  static Future<Map<String, dynamic>> createUsdTopupOrder({
    required String agentFxOfferId,
    required double amountUsd,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'agentFxOfferId': agentFxOfferId,
            'amountUsd': amountUsd,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Could not create order');
  }

  static Future<List<dynamic>?> myUsdTopupOrders() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/usd-topup/orders/mine'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> usdTopupOrder(String orderId) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/usd-topup/orders/$orderId'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Uploads a payment screenshot (data URL) as proof the agent was paid.
  static Future<Map<String, dynamic>> uploadUsdTopupProof({
    required String orderId,
    required String proofImageDataUrl,
    String? reference,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders/$orderId/proof'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'proofImage': proofImageDataUrl,
            if (reference != null && reference.isNotEmpty)
              'reference': reference,
          }),
        )
        .timeout(const Duration(seconds: 40));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not upload proof');
  }

  static Future<Map<String, dynamic>> cancelUsdTopupOrder(
    String orderId,
  ) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders/$orderId/cancel'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not cancel order');
  }

  /// USD top-up orders assigned to the caller's agent profile.
  static Future<List<dynamic>?> assignedUsdTopupOrders({String? status}) async {
    if (!hasSession) return null;
    try {
      final uri = Uri.parse('$baseUrl/usd-topup/orders/assigned').replace(
        queryParameters:
            (status != null && status.isNotEmpty) ? {'status': status} : null,
      );
      final res = await http
          .get(uri, headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> confirmUsdTopupOrder(
    String orderId,
  ) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders/$orderId/confirm'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not release this order',
    );
  }

  static Future<Map<String, dynamic>> rejectUsdTopupOrder(
    String orderId, {
    String? note,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders/$orderId/reject'),
          headers: _headers(authed: true),
          body: jsonEncode({if (note != null && note.isNotEmpty) 'note': note}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(body['error'] as String? ?? 'Could not reject order');
  }

  /// The chat thread for a USD top-up order, visible to the customer or
  /// the assigned agent.
  static Future<List<dynamic>?> usdTopupOrderMessages(String orderId) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/usd-topup/orders/$orderId/messages'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>> sendUsdTopupOrderMessage(
    String orderId,
    String body,
  ) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/usd-topup/orders/$orderId/messages'),
          headers: _headers(authed: true),
          body: jsonEncode({'body': body}),
        )
        .timeout(_timeout);
    final decoded = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return decoded;
    throw ApiException(decoded['error'] as String? ?? 'Could not send message');
  }

  // ── Pay bills ────────────────────────────────────────────────────

  /// Pays a biller (KPLC, water, DSTV, etc.) directly from the wallet.
  static Future<Map<String, dynamic>> payBill({
    required String billerName,
    required String accountNumber,
    required String currency,
    required double amount,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/bills/pay'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'billerName': billerName,
            'accountNumber': accountNumber,
            'currency': currency.toUpperCase(),
            'amount': amount,
          }),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 201) return body;
    throw ApiException(body['error'] as String? ?? 'Payment failed');
  }

  static Future<List<dynamic>?> myBillPayments() async {
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/bills/me'), headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  // ── Security / PIN ──────────────────────────────────────────────

  /// Sets or changes the 4-digit transaction PIN. [currentPin] is required
  /// only when a PIN is already set.
  static Future<void> setPin({required String pin, String? currentPin}) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/pin'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'pin': pin,
            if (currentPin != null) 'currentPin': currentPin,
          }),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not set PIN');
  }

  /// Verifies a PIN against the stored hash. Returns false if no PIN has
  /// been set yet (callers should treat that as "set it now").
  static Future<bool> verifyPin(String pin) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/pin/verify'),
          headers: _headers(authed: true),
          body: jsonEncode({'pin': pin}),
        )
        .timeout(_timeout);
    if (res.statusCode != 200) return false;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return body['verified'] == true;
  }

  static Future<void> clearSession() async {
    await _prefs.remove(_tokenKey);
  }

  // ── Profile ──────────────────────────────────────────────────────

  /// Syncs which channels the backend is allowed to actually send real
  /// notifications on (services/notify.js). Best-effort — a sync failure
  /// shouldn't block the UI toggle from flipping locally.
  static Future<void> setNotificationPrefs({
    required bool push,
    required bool email,
  }) async {
    if (!hasSession) return;
    try {
      await http
          .post(
            Uri.parse('$baseUrl/auth/notification-prefs'),
            headers: _headers(authed: true),
            body: jsonEncode({'push': push, 'email': email}),
          )
          .timeout(_timeout);
    } catch (_) {
      // best-effort
    }
  }

  /// Uploads a profile photo. [bytes] is the raw (not base64-encoded)
  /// image data; [contentType] must be image/jpeg, image/png, or
  /// image/webp. Returns the new public avatar URL.
  // ── KYC review (agents / Trustee agents, and HQ for admin) ──────────

  static String _kycBase(bool admin) =>
      admin ? '$baseUrl/admin/kyc' : '$baseUrl/agents/kyc';

  static Future<Map<String, dynamic>> _kycCall(
    String method,
    String url, {
    Map<String, dynamic>? body,
  }) async {
    http.Response res;
    try {
      final uri = Uri.parse(url);
      res = await (method == 'GET'
              ? http.get(uri, headers: _headers(authed: true))
              : http.post(
                uri,
                headers: _headers(authed: true),
                body: jsonEncode(body ?? {}),
              ))
          .timeout(const Duration(seconds: 45));
    } catch (_) {
      throw ApiException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    final decoded = _decodeObject(res.body);
    if (res.statusCode == 200) return decoded;
    throw ApiException(
      decoded['error'] as String? ?? 'Request failed (${res.statusCode}).',
      code: decoded['code'] as String?,
      data: decoded,
    );
  }

  static Future<List<Map<String, dynamic>>> kycPending({
    bool admin = false,
  }) async {
    final body = await _kycCall('GET', '${_kycBase(admin)}/pending');
    final list = body['customers'] as List<dynamic>? ?? const [];
    return list.whereType<Map<String, dynamic>>().toList();
  }

  static Future<Map<String, dynamic>> kycDocuments(
    String userId, {
    bool admin = false,
  }) => _kycCall('GET', '${_kycBase(admin)}/$userId/documents');

  /// Approves the customer and returns { walletNumber, card? }. When
  /// [cardUid] is given (a card the reviewer just scanned), that card is
  /// linked to the customer in the same step; a card problem fails the
  /// whole approval so nothing is half-done.
  static Future<Map<String, dynamic>> kycApprove(
    String userId, {
    bool admin = false,
    String? cardUid,
  }) => _kycCall(
    'POST',
    '${_kycBase(admin)}/$userId/approve',
    body: {if (cardUid != null) 'cardUid': cardUid},
  );

  /// "Request changes": [issues] are the problems the reviewer ticked,
  /// [reason] an optional note. The customer gets them as a chat message.
  static Future<void> kycReject(
    String userId,
    String reason, {
    bool admin = false,
    List<String> issues = const [],
  }) => _kycCall(
    'POST',
    '${_kycBase(admin)}/$userId/reject',
    body: {'reason': reason, 'issues': issues},
  );

  /// The customer's own transactions, newest first (GET /wallet/activity).
  static Future<List<dynamic>?> activity({int limit = 100}) async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/wallet/activity?limit=$limit'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// "Skip for now" on the agent-code prompt; asked again after a day.
  static Future<void> skipAgentPrompt() async {
    try {
      await http
          .post(
            Uri.parse('$baseUrl/auth/agent-code/skip'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
    } catch (_) {
      // Not important enough to bother the user about.
    }
  }

  /// The signed-in agent's own numbers (customers, merchants, volumes,
  /// commission). Null when not an agent or offline.
  static Future<Map<String, dynamic>?> agentDashboard() async {
    if (!hasSession) return null;
    try {
      final res = await http
          .get(Uri.parse('$baseUrl/agents/dashboard'), headers: _headers(authed: true))
          .timeout(_timeout);
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Links the signed-in customer to the Agent / Trustee Agent who
  /// onboarded them. Returns the agent's business name.
  static Future<String> linkAgent(String agentCode) async {
    http.Response res;
    try {
      res = await http
          .post(
            Uri.parse('$baseUrl/auth/agent-code'),
            headers: _headers(authed: true),
            body: jsonEncode({'agentCode': agentCode}),
          )
          .timeout(_timeout);
    } catch (_) {
      throw ApiException(
        "Can't reach Fareenn right now. Check your connection and try again.",
      );
    }
    final body = _decodeObject(res.body);
    if (res.statusCode == 200) {
      return body['agentName'] as String? ?? 'your agent';
    }
    throw ApiException(
      body['error'] as String? ?? 'Could not link the agent code.',
    );
  }

  static Future<String> uploadAvatar({
    required List<int> bytes,
    required String contentType,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/avatar'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'imageBase64': base64Encode(bytes),
            'contentType': contentType,
          }),
        )
        .timeout(const Duration(seconds: 45));
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body['avatarUrl'] as String;
    throw ApiException(body['error'] as String? ?? 'Could not upload photo');
  }

  static Future<void> updateFullName(String fullName) async {
    final res = await http
        .patch(
          Uri.parse('$baseUrl/auth/profile'),
          headers: _headers(authed: true),
          body: jsonEncode({'fullName': fullName}),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not update name');
  }

  /// Starts an email change — sends a code to [newEmail]. The account's
  /// email doesn't switch until [confirmEmailChange] verifies it.
  static Future<Map<String, dynamic>> requestEmailChange(
    String newEmail,
  ) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/email/change'),
          headers: _headers(authed: true),
          body: jsonEncode({'newEmail': newEmail}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body;
    throw ApiException(
      body['error'] as String? ?? 'Could not start email change',
    );
  }

  /// Confirms the code sent by [requestEmailChange]; returns the new email
  /// on success.
  static Future<String> confirmEmailChange(String code) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/email/change/confirm'),
          headers: _headers(authed: true),
          body: jsonEncode({'code': code}),
        )
        .timeout(_timeout);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode == 200) return body['email'] as String;
    throw ApiException(body['error'] as String? ?? 'Incorrect code');
  }

  /// Sets or changes the login password. [currentPassword] is required
  /// only when the account already has one.
  static Future<void> changePassword({
    required String newPassword,
    String? currentPassword,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/password/change'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'newPassword': newPassword,
            if (currentPassword != null) 'currentPassword': currentPassword,
          }),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not change password');
  }

  // ── Wallet ID ────────────────────────────────────────────────────

  /// Live availability check while the user types a username on the
  /// Wallet ID setup screen.
  static Future<bool> checkUsernameAvailable(String username) async {
    final res = await http
        .get(
          Uri.parse(
            '$baseUrl/auth/wallet-id/check-username?value=${Uri.encodeQueryComponent(username)}',
          ),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
    if (res.statusCode != 200) return false;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    return body['available'] == true;
  }

  /// Sets which identifier (phone, email, or a chosen username) this user
  /// hands out to receive money from other Fareenn users.
  static Future<void> setWalletId({
    required String type,
    String? username,
  }) async {
    final res = await http
        .post(
          Uri.parse('$baseUrl/auth/wallet-id'),
          headers: _headers(authed: true),
          body: jsonEncode({
            'type': type,
            if (username != null) 'username': username,
          }),
        )
        .timeout(_timeout);
    if (res.statusCode == 200) return;
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    throw ApiException(body['error'] as String? ?? 'Could not set Wallet ID');
  }

  // ── Frequent recipients ─────────────────────────────────────────

  static Future<List<Map<String, dynamic>>> frequentRecipients() async {
    if (!hasSession) return [];
    try {
      final res = await http
          .get(
            Uri.parse('$baseUrl/transfers/frequent-recipients'),
            headers: _headers(authed: true),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) return [];
      return (jsonDecode(res.body) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  static Future<void> removeFrequentRecipient(String id) async {
    await http
        .delete(
          Uri.parse('$baseUrl/transfers/frequent-recipients/$id'),
          headers: _headers(authed: true),
        )
        .timeout(_timeout);
  }
}

class ApiException implements Exception {
  final String message;

  /// Machine-readable reason from the backend (e.g. 'PIN_REQUIRED'), if any.
  final String? code;

  /// The full error body, for screens that need extra fields.
  final Map<String, dynamic>? data;
  ApiException(this.message, {this.code, this.data});
  @override
  String toString() => message;
}

/// Backend answer to POST /auth/firebase.
class FirebaseSignInResult {
  final bool isNewUser;
  final bool profileComplete;
  final bool hasPin;
  final bool needsContact;
  final String firstName;
  final String lastName;
  final String fullName;
  final String email;
  final String phone;

  const FirebaseSignInResult({
    required this.isNewUser,
    required this.profileComplete,
    required this.hasPin,
    this.needsContact = false,
    required this.firstName,
    required this.lastName,
    required this.fullName,
    required this.email,
    required this.phone,
  });

  factory FirebaseSignInResult.fromJson(Map<String, dynamic> json) {
    final profile = Map<String, dynamic>.from(
      (json['profile'] as Map?) ?? const {},
    );
    String str(String key) => (profile[key] as String?)?.trim() ?? '';
    return FirebaseSignInResult(
      isNewUser: json['isNewUser'] == true,
      profileComplete: json['profileComplete'] == true,
      hasPin: json['hasPin'] == true,
      needsContact: json['needsContact'] == true,
      firstName: str('firstName'),
      lastName: str('lastName'),
      fullName: str('fullName'),
      email: str('email'),
      phone: str('phone'),
    );
  }
}
