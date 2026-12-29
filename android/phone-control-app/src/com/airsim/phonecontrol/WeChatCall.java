package com.airsim.phonecontrol;

import java.util.List;

/** Android's communication mix is usage-wide. Reject any ambiguous owner or route. */
record WeChatCall(String identity, boolean isolated) {
    record Capture(int uid, int session, boolean weChat, boolean silenced, boolean remote) {}
    record Player(int uid, boolean remote) {}

    static WeChatCall identify(boolean voip, List<Capture> captures, List<Player> players) {
        if (!voip || captures.size() != 1 || players.isEmpty()) return null;
        Capture input = captures.get(0);
        if (!input.weChat || input.silenced || input.uid <= 0 || input.session <= 0) return null;
        boolean isolated = input.remote;
        for (Player output : players) {
            if (output.uid != input.uid) return null;
            isolated &= output.remote;
        }
        return new WeChatCall(input.uid + "/" + input.session, isolated);
    }
}
