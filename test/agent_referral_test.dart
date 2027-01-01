import 'package:fareenn/services/auth_service.dart';
import 'package:fareenn/services/realtime_service.dart';
import 'package:fareenn/state/kash_app_state.dart';
import 'package:fareenn/widgets/agent_code_prompt.dart';
import 'package:fareenn/widgets/home_agent_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _State extends KashAppState {
  _State({this.status, this.ask = false});
  final String? status;
  final bool ask;
  @override
  String? get myAgentStatus => status;
  @override
  bool get shouldAskAgentCode => ask;
}

Future<void> _pump(WidgetTester tester, KashAppState state, Widget child) =>
    tester.pumpWidget(
      ChangeNotifierProvider<KashAppState>.value(
        value: state,
        child: MaterialApp(home: Scaffold(body: child)),
      ),
    );

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.init();
  });
  tearDown(() => RealtimeService.instance.stop());

  testWidgets('Home card: become, pending, dashboard', (tester) async {
    await _pump(tester, _State(), const HomeAgentCard());
    expect(find.text('Become a Fareenn agent'), findsOneWidget);
    expect(find.text('Apply'), findsOneWidget);

    await _pump(
      tester,
      _State(status: 'PENDING_REVIEW'),
      const HomeAgentCard(),
    );
    expect(find.text('Agent application sent'), findsOneWidget);

    await _pump(tester, _State(status: 'ACTIVE'), const HomeAgentCard());
    expect(find.text('Agent dashboard'), findsOneWidget);
  });

  testWidgets('agent code prompt shows only when needed', (tester) async {
    Widget opener() => Builder(
      builder:
          (context) => TextButton(
            onPressed: () => maybeAskAgentCode(context),
            child: const Text('go'),
          ),
    );

    await _pump(tester, _State(ask: false), opener());
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Who introduced you to Fareenn?'), findsNothing);

    await _pump(tester, _State(ask: true), opener());
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.text('Who introduced you to Fareenn?'), findsOneWidget);
    expect(find.text('Confirm'), findsOneWidget);

    // Empty code: explains instead of calling the server.
    await tester.tap(find.text('Confirm'));
    await tester.pump();
    expect(find.text("Enter your agent's code"), findsOneWidget);

    // Skip closes it and the action carries on.
    await tester.tap(find.text('Skip for now'));
    await tester.pumpAndSettle();
    expect(find.text('Who introduced you to Fareenn?'), findsNothing);
  });
}
