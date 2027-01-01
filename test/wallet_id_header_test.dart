import 'package:fareenn/screens/wallet_screen.dart';
import 'package:fareenn/services/auth_service.dart';
import 'package:fareenn/services/realtime_service.dart';
import 'package:fareenn/state/kash_app_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StateWithWalletId extends KashAppState {
  _StateWithWalletId() : super(profileName: 'Mohamed Ali');

  @override
  String? get walletNumber => '0001';
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.init();
  });

  testWidgets('home shows the Wallet ID under the greeting, tap copies it', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    // The test font draws every letter as a wide block, so some older rows
    // lower on the page overflow here but not on a phone; ignore those and
    // check the Wallet ID chip's own position instead.
    final original = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.toString().contains('overflowed')) return;
      original?.call(details);
    };
    addTearDown(() => FlutterError.onError = original);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );

    await tester.pumpWidget(
      ChangeNotifierProvider<KashAppState>(
        create: (_) => _StateWithWalletId(),
        child: const MaterialApp(home: WalletScreen()),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Hello, Mohamed'), findsOneWidget);
    expect(find.text('Wallet ID 0001'), findsOneWidget);
    // Sits under the greeting, above "Total balance", inside the screen.
    final hello = tester.getRect(find.text('Hello, Mohamed'));
    final chip = tester.getRect(find.text('Wallet ID 0001'));
    final total = tester.getRect(find.text('Total balance'));
    expect(chip.top, greaterThan(hello.bottom));
    expect(total.top, greaterThan(chip.bottom));
    expect(chip.right, lessThan(390));

    await tester.tap(find.text('Wallet ID 0001'));
    await tester.pump();
    expect(copied, '0001');
    expect(find.text('Wallet ID 0001 copied'), findsOneWidget);

    // Let the snack bar finish and dispose the screen's timers.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox());
    RealtimeService.instance.stop();
    await tester.pump(const Duration(seconds: 6));
  });
}
