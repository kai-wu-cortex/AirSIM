package com.airsim.phonecontrol;

import com.google.android.mms.pdu.*;
import java.util.Arrays;

/** A successful HTTP transaction alone does not prove that the MMSC accepted the message. */
final class LocalMMSReceipt {
  static String state(byte[] response, byte[] transaction) {
    if (response == null || response.length == 0 || response.length > 1024 * 1024)
      return "unconfirmed";
    try {
      GenericPdu p = new PduParser(response).parse();
      if (!(p instanceof SendConf s) || !Arrays.equals(transaction, s.getTransactionId()))
        return "unconfirmed";
      return s.getResponseStatus() == PduHeaders.RESPONSE_STATUS_OK ? "sent" : "failed";
    } catch (RuntimeException e) {
      return "unconfirmed";
    }
  }
}
