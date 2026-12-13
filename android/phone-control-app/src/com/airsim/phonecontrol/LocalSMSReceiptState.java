package com.airsim.phonecontrol;

/** One durable slot per segment. Pending reports never imply delivery. */
final class LocalSMSReceiptState {
  static String reduce(int[] sent, int[] delivered) {
    if (sent.length == 0 || sent.length != delivered.length)
      throw new IllegalArgumentException("Invalid receipts");
    boolean allSent = true, allDelivered = true, sendFailed = false, deliveryFailed = false;
    for (int i = 0; i < sent.length; i++) {
      allSent &= sent[i] == 1;
      allDelivered &= delivered[i] == 1;
      sendFailed |= sent[i] == 0;
      deliveryFailed |= delivered[i] == 0;
    }
    if (sendFailed) return "failed";
    if (allDelivered) return "delivered";
    if (deliveryFailed) return "undelivered";
    return allSent ? "sent" : "sending";
  }

  static int delivery(int result, int status) {
    if (result != -1) return 0;
    if (status < 0) return -1;
    return status < 32 ? 1 : status < 64 ? -1 : 0;
  }
}
