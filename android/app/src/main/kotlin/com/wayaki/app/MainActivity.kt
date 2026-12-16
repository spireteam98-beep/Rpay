package com.wayaki.app

import android.content.ComponentName
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.nfc.NdefMessage
import android.nfc.NdefRecord
import android.nfc.NfcAdapter
import android.nfc.cardemulation.CardEmulation
import android.media.MediaPlayer
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity (not FlutterActivity) is required by local_auth
// for the Face / fingerprint prompt.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // "fareenn/sound": short UI sounds without an extra audio plugin.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fareenn/sound")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "paymentSuccess" -> {
                        playRaw(R.raw.payment_success)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // "fareenn/tap_hce": the merchant's Charge screen turns this phone
        // into an NFC tag holding the payment request (TapHceService).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fareenn/tap_hce")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val url = call.argument<String>("url")
                        val adapter = NfcAdapter.getDefaultAdapter(this)
                        when {
                            url == null -> result.error("bad_args", "Missing link", null)
                            adapter == null ||
                                !packageManager.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION) ->
                                result.error("unsupported", "This phone can't take tap payments (no NFC).", null)
                            !adapter.isEnabled ->
                                result.error("nfc_off", "Turn on NFC in your phone settings to take tap payments.", null)
                            else -> {
                                val message = NdefMessage(arrayOf(NdefRecord.createUri(url)))
                                TapHceService.setMessage(message.toByteArray())
                                preferTapService(adapter, true)
                                result.success(null)
                            }
                        }
                    }
                    "stop" -> {
                        TapHceService.setMessage(null)
                        NfcAdapter.getDefaultAdapter(this)?.let { preferTapService(it, false) }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // While charging, Fareenn's tag service wins over any other app that
    // registered the same NFC tag ID on this phone.
    private fun preferTapService(adapter: NfcAdapter, on: Boolean) {
        try {
            val emulation = CardEmulation.getInstance(adapter)
            if (on) {
                emulation.setPreferredService(this, ComponentName(this, TapHceService::class.java))
            } else {
                emulation.unsetPreferredService(this)
            }
        } catch (_: Exception) {
            // Older phones without a preferred service: the tag still works.
        }
    }

    override fun onDestroy() {
        TapHceService.setMessage(null)
        super.onDestroy()
    }

    // USAGE_MEDIA plays on the music stream, which Android does not mute
    // when the ringer is in silent or vibrate mode (unlike the notification
    // stream) - a card payment confirmation must always be heard, without
    // the merchant having to touch the device's volume.
    private fun playRaw(resId: Int) {
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val player = MediaPlayer.create(this, resId, attrs, 0) ?: return
        player.setOnCompletionListener { it.release() }
        player.setVolume(1f, 1f)
        player.start()
    }
}
