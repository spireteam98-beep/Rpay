import 'package:fareenn/models/activity_item.dart';
import 'package:fareenn/services/auth_service.dart';
import 'package:fareenn/services/fareenn_links.dart';
import 'package:fareenn/services/realtime_service.dart';
import 'package:fareenn/state/kash_app_state.dart';
import 'package:fareenn/widgets/activity_tile.dart';
import 'package:fareenn/widgets/invite_friends.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Agent extends KashAppState {
  @override
  bool get isActiveAgent => true;
  @override
  String? get inviteAgentCode => 'AG123456';
  @override
  String? get walletNumber => '0007';
}

class _Plain extends KashAppState {
  @override
  String? get inviteAgentCode => null;
  @override
  String? get walletNumber => '0042';
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.init();
  });
  tearDown(() => RealtimeService.instance.stop());

  group('parseFareennQr', () {
    test('person pay link', () {
      final qr = parseFareennQr(personPayLink('0001'));
      expect(qr?.kind, FareennQrKind.person);
      expect(qr?.value, '0001');
    });
    test('merchant by ID, till, or bare number', () {
      expect(
        parseFareennQr(merchantPayLink('001'))?.kind,
        FareennQrKind.merchant,
      );
      expect(
        parseFareennQr('https://www.fareenn.com/app/?pay=351428')?.value,
        '351428',
      );
      expect(parseFareennQr('002')?.kind, FareennQrKind.merchant);
    });
    test('rejects anything else', () {
      expect(parseFareennQr(''), isNull);
      expect(parseFareennQr('hello'), isNull);
      expect(parseFareennQr('https://example.com/?x=1'), isNull);
      expect(parseFareennQr('https://fareenn.com/app/?to=ab'), isNull);
    });
  });

  test('invite carries the install link, agent code and Wallet ID', () {
    final agent = inviteMessage(_Agent());
    expect(agent, contains(kInviteInstallUrl));
    expect(agent, contains('enter AG123456'));
    final plain = inviteMessage(_Plain());
    expect(plain, contains(kInviteInstallUrl));
    expect(plain, contains('enter 0042'));
  });

  testWidgets('activity rows show sign, currency and status', (tester) async {
    final items = [
      ActivityItem.fromJson({
        'id': 'a',
        'kind': 'transfer',
        'direction': 'in',
        'title': 'From Omar',
        'subtitle': 'Wallet ID 0003',
        'amount': 4,
        'currency': 'USD',
        'status': 'Completed',
        'at': DateTime.now().toIso8601String(),
      }),
      ActivityItem.fromJson({
        'id': 'b',
        'kind': 'mobile_send',
        'direction': 'out',
        'title': 'To +254712345678',
        'subtitle': 'M-Pesa send',
        'amount': 200,
        'currency': 'KES',
        'status': 'On hold',
        'at': DateTime.now().toIso8601String(),
      }),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [for (final i in items) ActivityTile(item: i)],
          ),
        ),
      ),
    );
    expect(find.text('+USD 4.00'), findsOneWidget);
    expect(find.text('-KES 200.00'), findsOneWidget);
    expect(find.text('On hold'), findsOneWidget);
    await tester.tap(find.text('To +254712345678'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining("You'll get a notification when it's paid"),
      findsOneWidget,
    );
  });
}
