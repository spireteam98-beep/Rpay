package com.wayaki.app

import android.nfc.cardemulation.HostApduService
import android.os.Bundle

/**
 * Phone-to-phone tap to pay, merchant side: while the merchant's Charge
 * screen waits for a phone payment, this phone answers NFC readers as a
 * standard NFC Forum Type 4 tag holding one link, the payment request:
 * https://fareenn.com/app/?tap=CODE
 *
 * The customer's phone (iPhone or Android) reads that link with Fareenn's
 * Tap to pay, shows the merchant and amount, asks for the PIN and pays
 * through the server. The tag carries only the one-time code; no money or
 * account data passes over NFC.
 *
 * With no request waiting, [ndefFile] is null and the phone answers
 * "not found", so it never looks like a tag by accident.
 */
class TapHceService : HostApduService() {

    companion object {
        /** NLEN (2 bytes) + the NDEF message, or null when not charging. */
        @Volatile
        var ndefFile: ByteArray? = null

        /** NDEF Tag Application (NFC Forum Type 4 Tag spec). */
        private val NDEF_AID = hex("D2760000850101")
        private val CC_FILE_ID = hex("E103")
        private val NDEF_FILE_ID = hex("E104")

        private val OK = hex("9000")
        private val NOT_FOUND = hex("6A82")
        private val WRONG_P1P2 = hex("6B00")
        private val NOT_SUPPORTED = hex("6D00")

        /** Capability container: version 2.0, read-only NDEF file E104. */
        private val CC_FILE = hex(
            "000F" + // CCLEN
                "20" + // mapping version 2.0
                "007F" + // MLe: max bytes per READ BINARY
                "007F" + // MLc: max bytes per UPDATE BINARY
                "04" + "06" + // NDEF File Control TLV
                "E104" + // file id
                "0400" + // max NDEF file size (1 KB)
                "00" + // read access: open
                "FF", // write access: none
        )

        fun setMessage(message: ByteArray?) {
            ndefFile = message?.let {
                byteArrayOf((it.size shr 8).toByte(), (it.size and 0xFF).toByte()) + it
            }
        }

        private fun hex(s: String): ByteArray =
            ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
    }

    private enum class Selected { NONE, APP, CC, NDEF }

    private var selected = Selected.NONE

    override fun processCommandApdu(apdu: ByteArray, extras: Bundle?): ByteArray {
        val file = ndefFile ?: return NOT_FOUND
        if (apdu.size < 4) return NOT_SUPPORTED
        val ins = apdu[1].toInt() and 0xFF
        val p1 = apdu[2].toInt() and 0xFF
        val p2 = apdu[3].toInt() and 0xFF

        return when (ins) {
            0xA4 -> select(apdu, p1)
            0xB0 -> {
                val offset = (p1 shl 8) or p2
                val le = if (apdu.size > 4) (apdu[4].toInt() and 0xFF).let { if (it == 0) 256 else it } else 256
                val data = when (selected) {
                    Selected.CC -> CC_FILE
                    Selected.NDEF -> file
                    else -> return NOT_FOUND
                }
                if (offset > data.size) return WRONG_P1P2
                val end = minOf(data.size, offset + le)
                data.copyOfRange(offset, end) + OK
            }
            else -> NOT_SUPPORTED
        }
    }

    private fun select(apdu: ByteArray, p1: Int): ByteArray {
        if (apdu.size < 5) return NOT_FOUND
        val lc = apdu[4].toInt() and 0xFF
        if (apdu.size < 5 + lc) return NOT_FOUND
        val id = apdu.copyOfRange(5, 5 + lc)
        return when {
            p1 == 0x04 && id.contentEquals(NDEF_AID) -> {
                selected = Selected.APP; OK
            }
            p1 == 0x00 && selected != Selected.NONE && id.contentEquals(CC_FILE_ID) -> {
                selected = Selected.CC; OK
            }
            p1 == 0x00 && selected != Selected.NONE && id.contentEquals(NDEF_FILE_ID) -> {
                selected = Selected.NDEF; OK
            }
            else -> NOT_FOUND
        }
    }

    override fun onDeactivated(reason: Int) {
        selected = Selected.NONE
    }
}
