import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/fareenn_links.dart';
import '../state/kash_app_state.dart';
import 'bybit_wallet_ui.dart';
import 'touch_scale.dart';

/// The invite message: the iPhone install link plus the referral code the
/// new person enters when the app asks "Who introduced you?" (yours if you
/// are an agent, otherwise your agent's) and your Wallet ID.
String inviteMessage(KashAppState s) {
  final code = s.inviteAgentCode;
  final walletId = s.walletNumber;
  return [
    'Join me on Fareenn: send money, pay shops and top up in seconds.',
    '',
    'Install on iPhone: $kInviteInstallUrl',
    if (code != null && code.isNotEmpty)
      'When the app asks who introduced you, enter code $code.',
    if (walletId != null && walletId.isNotEmpty)
      'Then send me money with my Wallet ID $walletId.',
  ].join('\n');
}

Future<void> inviteFriends(BuildContext context) {
  final s = context.read<KashAppState>();
  return SharePlus.instance.share(
    ShareParams(text: inviteMessage(s), subject: 'Join me on Fareenn'),
  );
}

/// Compact Home row: "Invite friends to Fareenn".
class HomeInviteTile extends StatelessWidget {
  const HomeInviteTile({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: TouchScale(
        onTap: () => inviteFriends(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: BybitPalette.hairline),
          ),
          child: const Row(
            children: [
              Icon(Icons.group_add_rounded, color: Colors.white, size: 22),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Invite friends to Fareenn',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Share the app link with your code',
                      style: TextStyle(
                        color: BybitPalette.muted,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.ios_share_rounded,
                color: BybitPalette.muted2,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
