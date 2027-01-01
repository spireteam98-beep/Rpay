import 'dart:async';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../constants/features.dart';
import '../services/api_service.dart';
import '../widgets/bybit_wallet_ui.dart';
import '../widgets/kash_widgets.dart' show kashRoute;
import '../widgets/polish.dart';
import '../widgets/touch_scale.dart';
import 'pay_merchant_screen.dart';
import 'tap_to_pay_screen.dart';
import '../services/fareenn_links.dart';
import 'quick_send_screen.dart';

/// Till numbers are 6 digits (see merchants.till_number).
const int kTillLength = 6;

/// Merchant IDs are 3 digits: 001, 002, … (a person's Wallet ID has 4).
const int kMerchantIdLength = 3;

/// Reads a till number out of a scanned merchant QR code. Fareenn merchant
/// QR codes hold the payment link (`https://fareenn.com/app/?pay=TILL`, see
/// merchant_screen.dart paymentLink); a bare 6-digit till also works.
/// Returns null for anything else.
String? tillFromQrValue(String? raw) {
  final qr = parseFareennQr(raw);
  return qr?.kind == FareennQrKind.merchant ? qr!.value : null;
}

/// The red Pay button: pay a business by scanning its QR code or by typing
/// its 6-digit till number. Both end on [PayMerchantScreen] (merchant name,
/// amount, PIN).
class MerchantPayScreen extends StatefulWidget {
  const MerchantPayScreen({super.key});

  @override
  State<MerchantPayScreen> createState() => _MerchantPayScreenState();
}

class _MerchantPayScreenState extends State<MerchantPayScreen> {
  final _tillController = TextEditingController();
  bool _showTillEntry = false;
  bool _looking = false;
  Map<String, dynamic>? _merchant;
  String? _lookupError;

  @override
  void dispose() {
    _lookupDebounce?.cancel();
    _tillController.dispose();
    super.dispose();
  }

  Future<void> _scanQr() async {
    final qr = await Navigator.of(
      context,
    ).push<FareennQr>(kashRoute(const MerchantQrScanScreen()));
    if (qr == null || !mounted) return;
    if (qr.kind == FareennQrKind.person) {
      // A person's QR: straight to amount and Send.
      Navigator.of(context).pushReplacement(
        kashRoute(QuickSendScreen(recipient: qr.value)),
      );
      return;
    }
    _openPay(qr.value);
  }

  void _openPay(String till, {Map<String, dynamic>? merchant}) {
    Navigator.of(context).pushReplacement(
      kashRoute(PayMerchantScreen(tillNumber: till, initialMerchant: merchant)),
    );
  }

  Timer? _lookupDebounce;

  /// The short Merchant ID (3 digits, e.g. 001) is looked up once typed;
  /// a 6-digit till number still works for older QR stickers.
  void _onTillChanged(String value) {
    _lookupDebounce?.cancel();
    setState(() {
      _merchant = null;
      _lookupError = null;
    });
    if (value.length == kTillLength) {
      _lookup(value);
    } else if (value.length == kMerchantIdLength) {
      // Wait a moment in case a 6-digit till number is being typed.
      _lookupDebounce = Timer(
        const Duration(milliseconds: 500),
        () => _lookup(value),
      );
    }
  }

  Future<void> _lookup(String value) async {
    if (!mounted || _tillController.text != value) return;
    FocusScope.of(context).unfocus();
    setState(() => _looking = true);
    final merchant = await ApiService.merchantByTill(value);
    if (!mounted || _tillController.text != value) return;
    setState(() {
      _looking = false;
      _merchant = merchant;
      _lookupError =
          merchant == null
              ? (value.length == kMerchantIdLength
                  ? 'No active business has Merchant ID $value.'
                  : 'No active business has till number $value.')
              : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: BybitPalette.bg,
      appBar: const BybitSubHeader('Pay merchant'),
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'How do you want to pay?',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                tapToPayEnabled
                    ? "Scan the business's QR code, enter its Merchant ID, or tap its phone."
                    : "Scan the business's Fareenn QR code, or enter its Merchant ID.",
                style: const TextStyle(
                  color: BybitPalette.muted,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 20),
              _OptionCard(
                icon: Icons.qr_code_scanner_rounded,
                title: 'Scan QR code',
                subtitle: "A shop's or a friend's Fareenn QR, or a photo of one",
                onTap: _scanQr,
              ),
              const SizedBox(height: 12),
              _OptionCard(
                icon: Icons.dialpad_rounded,
                title: 'Enter Merchant ID',
                subtitle: 'The short number shown by the business, e.g. 001',
                selected: _showTillEntry,
                onTap: () => setState(() => _showTillEntry = true),
              ),
              if (tapToPayEnabled) ...[
                const SizedBox(height: 12),
                _OptionCard(
                  icon: Icons.contactless_rounded,
                  title: "Tap merchant's phone",
                  subtitle: 'Hold your phone against their Fareenn phone (NFC)',
                  onTap:
                      () => Navigator.of(
                        context,
                      ).pushReplacement(kashRoute(const TapToPayScreen())),
                ),
              ],
              if (_showTillEntry) ...[
                const SizedBox(height: 20),
                BybitTextField(
                  label: 'Merchant ID',
                  hint: 'e.g. 001 (or 6-digit till number)',
                  icon: Icons.storefront_rounded,
                  controller: _tillController,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(kTillLength),
                  ],
                  errorText: _lookupError,
                  onChanged: _onTillChanged,
                ),
                const SizedBox(height: 14),
                if (_looking)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(8),
                      child: CircularProgressIndicator(
                        color: BybitPalette.accent,
                      ),
                    ),
                  )
                else if (_merchant != null)
                  _MerchantFound(merchant: _merchant!),
                const SizedBox(height: 20),
                BybitPrimaryButton(
                  label: 'Continue',
                  enabled: _merchant != null && !_looking,
                  onTap:
                      () => _openPay(
                        _merchant?['till_number']?.toString() ??
                            _tillController.text,
                        merchant: _merchant,
                      ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool selected;

  const _OptionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: title,
      child: TouchScale(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: BybitPalette.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? BybitPalette.accent : const Color(0xFF2C2C2E),
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  color: BybitPalette.surface2,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: BybitPalette.accent, size: 23),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: BybitPalette.muted,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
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
    );
  }
}

class _MerchantFound extends StatelessWidget {
  final Map<String, dynamic> merchant;
  const _MerchantFound({required this.merchant});

  @override
  Widget build(BuildContext context) {
    final name = merchant['name'] as String? ?? 'Business';
    final type = merchant['business_type'] as String?;
    final merchantId = merchant['merchant_number'] as String?;
    final subtitle = [
      if (merchantId != null && merchantId.isNotEmpty)
        'Merchant ID $merchantId',
      if (type != null && type.isNotEmpty) type,
    ].join(' · ');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: BybitPalette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: BybitPalette.accent.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          const Icon(Icons.verified_rounded, color: BybitPalette.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: BybitPalette.muted,
                      fontSize: 12.5,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Camera QR scanner with an "Upload from photos" option. Pops with the
/// Fareenn QR it read: a business (Merchant ID / till) or a person.
class MerchantQrScanScreen extends StatefulWidget {
  const MerchantQrScanScreen({super.key});

  @override
  State<MerchantQrScanScreen> createState() => _MerchantQrScanScreenState();
}

class _MerchantQrScanScreenState extends State<MerchantQrScanScreen> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _done = false;
  bool _analyzing = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleValues(Iterable<String?> values) {
    if (_done) return;
    for (final value in values) {
      final qr = parseFareennQr(value);
      if (qr != null) {
        _done = true;
        HapticFeedback.mediumImpact();
        Navigator.of(context).pop(qr);
        return;
      }
    }
    BybitToast.error(context, "That isn't a Fareenn QR code.");
  }

  Future<void> _uploadPhoto() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null || !mounted) return;
    setState(() => _analyzing = true);
    try {
      final capture = await _controller.analyzeImage(
        picked.path,
        formats: const [BarcodeFormat.qrCode],
      );
      if (!mounted) return;
      final values = capture?.barcodes.map((b) => b.rawValue) ?? const [];
      if (values.isEmpty) {
        BybitToast.error(context, 'No QR code found in that photo.');
      } else {
        _handleValues(values);
      }
    } catch (err) {
      debugPrint('[Pay] QR photo analysis failed: $err');
      if (mounted) BybitToast.error(context, 'Could not read that photo.');
    } finally {
      if (mounted) setState(() => _analyzing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: const BybitSubHeader('Scan QR code'),
      body: Stack(
        children: [
          Positioned.fill(
            child: MobileScanner(
              controller: _controller,
              onDetect:
                  (capture) =>
                      _handleValues(capture.barcodes.map((b) => b.rawValue)),
              errorBuilder: (context, error) => const _CameraUnavailable(),
            ),
          ),
          // Aiming frame, only while the camera works (otherwise the
          // "camera not available" message sits there instead).
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _controller,
            builder:
                (context, state, _) =>
                    state.error != null
                        ? const SizedBox.shrink()
                        : Center(
                          child: Container(
                            width: 250,
                            height: 250,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: Colors.white, width: 3),
                            ),
                          ),
                        ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 28,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    "Point the camera at the business's QR code",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  BybitPrimaryButton(
                    label:
                        _analyzing ? 'Reading photo...' : 'Upload from photos',
                    enabled: !_analyzing,
                    onTap: _uploadPhoto,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CameraUnavailable extends StatelessWidget {
  const _CameraUnavailable();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Camera not available. Allow camera access in Settings, or upload '
            'a photo of the QR code below.',
            textAlign: TextAlign.center,
            style: TextStyle(color: BybitPalette.muted, fontSize: 14),
          ),
        ),
      ),
    );
  }
}
