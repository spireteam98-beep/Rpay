import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../services/api_service.dart';
import '../state/kash_app_state.dart';
import 'bybit_wallet_ui.dart';

/// Asks "Who introduced you to Fareenn?" when the customer has no agent yet,
/// so the agent who brought them in gets credit (and commission on their
/// top-ups). Shown around top-up, send and pay; never blocks the action:
/// "Skip for now" carries on and asks again after a day.
Future<void> maybeAskAgentCode(BuildContext context) async {
  final state = context.read<KashAppState>();
  if (!state.shouldAskAgentCode) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder:
        (_) => ChangeNotifierProvider.value(
          value: state,
          child: const _AgentCodeSheet(),
        ),
  );
}

class _AgentCodeSheet extends StatefulWidget {
  const _AgentCodeSheet();

  @override
  State<_AgentCodeSheet> createState() => _AgentCodeSheetState();
}

class _AgentCodeSheetState extends State<_AgentCodeSheet> {
  final _code = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _link() async {
    final code = _code.text.trim();
    if (code.isEmpty) {
      setState(() => _error = "Enter your agent's code");
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final name = await ApiService.linkAgent(code);
      if (!mounted) return;
      context.read<KashAppState>().markAgentLinked(name);
      Navigator.of(context).pop();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Thanks! $name gets the credit.')));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _skip() {
    context.read<KashAppState>().markAgentPromptSkipped();
    ApiService.skipAgentPrompt();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        decoration: const BoxDecoration(
          color: BybitPalette.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: BybitPalette.muted.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: BybitPalette.accent.withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.support_agent_rounded,
                  color: BybitPalette.accent,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Who introduced you to Fareenn?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                "Enter your agent's code, or the Wallet ID of the friend who invited you, so they get credit. You only do this once, and it costs you nothing.",
                style: TextStyle(
                  color: BybitPalette.muted2,
                  fontSize: 13.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _code,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
                  LengthLimitingTextInputFormatter(12),
                ],
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.2,
                ),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: BybitPalette.input,
                  hintText: 'Agent code or Wallet ID, e.g. 0007',
                  hintStyle: const TextStyle(
                    color: BybitPalette.muted,
                    fontWeight: FontWeight.w500,
                    letterSpacing: 0,
                  ),
                  prefixIcon: const Icon(
                    Icons.badge_outlined,
                    color: BybitPalette.muted,
                  ),
                  errorText: _error,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                onSubmitted: (_) => _link(),
              ),
              const SizedBox(height: 16),
              BybitPrimaryButton(
                label: _saving ? 'Saving…' : 'Confirm',
                enabled: !_saving,
                onTap: _link,
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: _saving ? null : _skip,
                child: const Text(
                  'Skip for now',
                  style: TextStyle(color: BybitPalette.muted2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
