package app.autopilot.android;

import org.json.JSONObject;

/** Describes observed VpnService state, never a firewall or Android lockdown verdict. */
final class ProtectionStatus {
    static String describe(JSONObject state,JSONObject settings,boolean pending){
        boolean guarded=state!=null&&state.optBoolean("vpnInterface"),attached=guarded&&state.optBoolean("tun");
        String status=!guarded?"No active VPN interface":attached?"VPN interface active · native TUN attached":"VPN interface retained · native traffic paused";
        String mode=settings==null?"off":settings.optString("splitMode","off");
        boolean only="only".equals(mode)&&!ProductSettings.strings(settings.optJSONArray("onlyApps")).isEmpty();
        String scope=pending?"App routing changes pending; the existing interface keeps its previous app scope.":
            only?"Scope: selected apps only; Autopilot is excluded.":
            "bypass".equals(mode)?"Scope: apps except configured exclusions and Autopilot.":"Scope: apps except Autopilot.";
        return status+"\n"+scope+"\nWebsite DIRECT rules bypass the VPN outbound. Android lockdown status is not verified.";
    }
    private ProtectionStatus(){}
}
