package app.autopilot.android;

import org.json.JSONObject;
import org.junit.Test;
import static org.junit.Assert.*;

public final class ProtectionStatusTest {
    @Test public void interfaceAndConsumerAreIndependentObservables()throws Exception{
        JSONObject settings=new JSONObject().put("splitMode","off");
        assertTrue(ProtectionStatus.describe(new JSONObject().put("tun",true),settings,false).startsWith("No active VPN interface"));
        assertTrue(ProtectionStatus.describe(new JSONObject().put("vpnInterface",true).put("tun",false),settings,false).startsWith("VPN interface retained · native traffic paused"));
        assertTrue(ProtectionStatus.describe(new JSONObject().put("vpnInterface",true).put("tun",true),settings,false).startsWith("VPN interface active · native TUN attached"));
    }
    @Test public void desiredAppSettingsAreNotPresentedAsAppliedWhilePending()throws Exception{
        JSONObject state=new JSONObject().put("vpnInterface",true).put("tun",true),settings=new JSONObject().put("splitMode","only").put("onlyApps",new org.json.JSONArray().put("com.example.app"));
        String pending=ProtectionStatus.describe(state,settings,true);assertTrue(pending.contains("previous app scope"));assertFalse(pending.contains("Scope: selected apps only"));
        assertTrue(ProtectionStatus.describe(state,settings,false).contains("Scope: selected apps only"));
        assertTrue(ProtectionStatus.describe(state,settings.put("splitMode","bypass"),false).contains("configured exclusions"));
    }
    @Test public void coverageNeverAssertsAndroidLockdownOrWholeDeviceProtection(){
        String value=ProtectionStatus.describe(null,null,false);assertTrue(value.contains("DIRECT rules bypass"));assertTrue(value.contains("lockdown status is not verified"));assertFalse(value.contains("device protected"));
    }
    @Test public void emptyOnlyListMatchesExistingVpnServiceAllAppsDefault()throws Exception{
        String value=ProtectionStatus.describe(new JSONObject().put("vpnInterface",true).put("tun",true),new JSONObject().put("splitMode","only"),false);
        assertTrue(value.contains("Scope: apps except Autopilot."));assertFalse(value.contains("Scope: selected apps only"));
    }
}
