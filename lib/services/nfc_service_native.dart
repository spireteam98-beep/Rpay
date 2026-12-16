import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/platform_tags.dart';

import 'nfc_models.dart';

/// Native NFC through nfc_manager. Android can read/write the supported chip
/// families; iOS can read/write NDEF tags and expose the tag identifier.
class NfcService {
  static bool get supported => Platform.isAndroid || Platform.isIOS;

  /// iPhones read ISO 14443 (NTAG, MIFARE Ultralight/DESFire, Type 4) and
  /// ISO 15693 tags. Polling for FeliCa (ISO 18092) needs extra Info.plist
  /// system codes, and without them iOS refuses to start the session at
  /// all, so it is only polled on Android.
  static Set<NfcPollingOption> get _polling => Platform.isIOS
      ? {NfcPollingOption.iso14443, NfcPollingOption.iso15693}
      : NfcPollingOption.values.toSet();

  /// Turns the iOS reader sheet's own errors (cancel, timeout, system
  /// failure) into a message instead of leaving the caller waiting.
  static NfcErrorCallback _onError(Completer<dynamic> done) {
    return (NfcError error) async {
      if (done.isCompleted) return;
      switch (error.type) {
        case NfcErrorType.userCanceled:
          done.completeError(const NfcException('Card reading was cancelled.'));
        case NfcErrorType.sessionTimeout:
          done.completeError(const NfcException('No card detected. Try again.'));
        default:
          done.completeError(
            NfcException(
              error.message.isEmpty
                  ? 'NFC stopped unexpectedly. Try again.'
                  : 'NFC error: ${error.message}',
            ),
          );
      }
    };
  }

  /// Ends the session; on iOS shows a tick or the error on the sheet.
  static Future<void> _finish({String? ok, String? error}) async {
    try {
      if (Platform.isIOS) {
        await NfcManager.instance.stopSession(
          alertMessage: error == null ? ok : null,
          errorMessage: error,
        );
      } else {
        await NfcManager.instance.stopSession();
      }
    } catch (_) {
      // The session already closed itself.
    }
  }

  static Future<void> _ensureAvailable() async {
    if (!await NfcManager.instance.isAvailable()) {
      throw const NfcException(
        'Turn on NFC in your phone settings, then try again.',
      );
    }
  }

  static Future<NfcTap> read({
    Duration timeout = const Duration(seconds: 40),
  }) async {
    await _ensureAvailable();
    final done = Completer<NfcTap>();
    await NfcManager.instance.startSession(
      pollingOptions: _polling,
      alertMessage: 'Hold your Fareenn card near the top of your iPhone.',
      onError: _onError(done),
      onDiscovered: (NfcTag tag) async {
        String? failure;
        try {
          final uid = _uid(tag);
          if (uid.isEmpty)
            throw const NfcException(
              'This card has no readable ID. Use a Fareenn card.',
            );
          var data = '';
          final ndef = Ndef.from(tag);
          if (ndef != null) {
            final msg = ndef.cachedMessage ?? await ndef.read();
            data = _firstLink(msg);
          }
          if (!done.isCompleted) done.complete(NfcTap(uid: uid, data: data));
        } on NfcException catch (e) {
          failure = e.message;
          if (!done.isCompleted) done.completeError(e);
        } catch (_) {
          failure =
              'The card moved away too soon. Hold it still near the phone.';
          if (!done.isCompleted) done.completeError(NfcException(failure));
        } finally {
          await _finish(ok: 'Card read', error: failure);
        }
      },
    );
    return done.future.timeout(
      timeout,
      onTimeout: () {
        stop();
        throw const NfcException('No card detected. Try again.');
      },
    );
  }

  /// Reads the first link on an NFC tag (no card ID needed). Used by Tap to
  /// pay, where the "tag" is a merchant's Android phone (TapHceService.kt).
  static Future<String> readLink({
    required String prompt,
    required String done,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    await _ensureAvailable();
    final result = Completer<String>();
    await NfcManager.instance.startSession(
      pollingOptions: Platform.isIOS
          ? {NfcPollingOption.iso14443}
          : NfcPollingOption.values.toSet(),
      alertMessage: prompt,
      onError: _onError(result),
      onDiscovered: (NfcTag tag) async {
        String? failure;
        try {
          final ndef = Ndef.from(tag);
          final msg = ndef == null ? null : (ndef.cachedMessage ?? await ndef.read());
          final link = _firstLink(msg);
          if (link.isEmpty) {
            throw const NfcException(
              "That isn't a Fareenn merchant phone. Ask the merchant to start "
              'the payment on their phone, then tap again.',
            );
          }
          if (!result.isCompleted) result.complete(link);
        } on NfcException catch (e) {
          failure = e.message;
          if (!result.isCompleted) result.completeError(e);
        } catch (_) {
          failure = 'The phones moved apart too soon. Hold them still together.';
          if (!result.isCompleted) result.completeError(NfcException(failure));
        } finally {
          await _finish(ok: done, error: failure);
        }
      },
    );
    return result.future.timeout(
      timeout,
      onTimeout: () {
        stop();
        throw const NfcException('No card detected. Try again.');
      },
    );
  }

  static Future<void> writeUrl(
    String url, {
    Duration timeout = const Duration(seconds: 40),
  }) async {
    await _ensureAvailable();
    final done = Completer<void>();
    final message = NdefMessage([NdefRecord.createUri(Uri.parse(url))]);
    await NfcManager.instance.startSession(
      pollingOptions: _polling,
      alertMessage: 'Hold your new Fareenn card near the top of your iPhone.',
      onError: _onError(done),
      onDiscovered: (NfcTag tag) async {
        String? failure;
        try {
          final ndef = Ndef.from(tag);
          if (ndef != null) {
            if (!ndef.isWritable)
              throw const NfcException(
                'This card is locked and cannot be used.',
              );
            await ndef.write(message);
          } else {
            if (Platform.isIOS) {
              throw const NfcException(
                'This card cannot be set up on iPhone. Use a Fareenn NFC '
                '(NTAG) card, or set it up once on an Android phone.',
              );
            }
            final blank = NdefFormatable.from(tag);
            if (blank == null)
              throw const NfcException(
                'This card cannot store the Fareenn link.',
              );
            await blank.format(message); // e.g. a new MIFARE Classic 1K card
          }
          if (!done.isCompleted) done.complete();
        } on NfcException catch (e) {
          failure = e.message;
          if (!done.isCompleted) done.completeError(e);
        } catch (_) {
          failure = 'Could not save to the card. Hold it still and try again.';
          if (!done.isCompleted) done.completeError(NfcException(failure));
        } finally {
          await _finish(ok: 'Card saved', error: failure);
        }
      },
    );
    return done.future.timeout(
      timeout,
      onTimeout: () {
        stop();
        throw const NfcException('No card detected. Try again.');
      },
    );
  }

  static void stop() {
    NfcManager.instance.stopSession().catchError((_) {});
  }

  static String _uid(NfcTag tag) {
    Uint8List? id =
        NfcA.from(tag)?.identifier ?? MifareClassic.from(tag)?.identifier;
    if (id == null && Platform.isIOS) {
      id =
          MiFare.from(tag)?.identifier ??
          Iso7816.from(tag)?.identifier ??
          Iso15693.from(tag)?.identifier ??
          FeliCa.from(tag)?.currentIDm;
    }
    if (id == null) {
      final raw =
          (tag.data['nfca'] ?? tag.data['mifareclassic'])?['identifier'];
      if (raw is List) id = Uint8List.fromList(raw.cast<int>());
    }
    if (id == null) return '';
    return id
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  static const _uriPrefixes = [
    '',
    'http://www.',
    'https://www.',
    'http://',
    'https://',
    'tel:',
    'mailto:',
  ];

  /// First URI ("U") or text ("T") record of the card's NDEF message.
  static String _firstLink(NdefMessage? msg) {
    if (msg == null) return '';
    for (final r in msg.records) {
      if (r.typeNameFormat != NdefTypeNameFormat.nfcWellknown ||
          r.type.isEmpty ||
          r.payload.isEmpty)
        continue;
      if (r.type.length == 1 && r.type[0] == 0x55) {
        final code = r.payload[0];
        final prefix = code < _uriPrefixes.length ? _uriPrefixes[code] : '';
        return prefix + utf8.decode(r.payload.sublist(1), allowMalformed: true);
      }
      if (r.type.length == 1 && r.type[0] == 0x54) {
        final langLen = r.payload[0] & 0x3f;
        return utf8.decode(
          r.payload.sublist(1 + langLen),
          allowMalformed: true,
        );
      }
    }
    return '';
  }
}
