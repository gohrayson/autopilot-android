package app.autopilot.android;

import java.util.*;
import java.util.concurrent.*;
import org.junit.Test;
import org.json.*;
import static org.junit.Assert.*;

/** Exercises the exact predicates and async identity guard used by the controller. */
public class HealthFreshnessTest {
    private static final long NOW=1_000_000;
    private SelectionPolicy.Health active(long now){
        SelectionPolicy.Health h=new SelectionPolicy.Health("active","active","JP");
        h.claude=h.chatgpt=h.gemini="ok";h.servicesAt=NOW;h.transportVerified(now,222);return h;
    }
    @Test public void healthyWatchdogWithExpiredOrUnknownServicesDoesNotWarnOrRecoverAccounts(){
        long later=NOW+SelectionPolicy.SERVICE_TTL+1;SelectionPolicy.Health h=active(later);
        assertTrue(h.retainSelectedTransport(later));assertFalse(h.qualified(later));
        assertFalse(VpnEngine.retainedServiceFailure(h,later));assertFalse(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.HEALTHY,later));
        h.claude="error";assertFalse(VpnEngine.retainedServiceFailure(h,later));assertFalse(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.HEALTHY,later));
        h.servicesAt=later;h.claude="unknown";assertFalse(VpnEngine.retainedServiceFailure(h,later));assertFalse(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.HEALTHY,later));
        h.servicesAt=0;assertFalse(VpnEngine.retainedServiceFailure(h,later));assertFalse(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.HEALTHY,later));
    }
    @Test public void freshNegativeStillWarnsAndWatchdogFailureRemainsIndependent(){
        SelectionPolicy.Health h=active(NOW);h.claude="blocked";
        assertFalse(h.qualified(NOW));assertTrue(h.retainSelectedTransport(NOW));assertTrue(VpnEngine.retainedServiceFailure(h,NOW));
        assertTrue(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.HEALTHY,NOW));
        h.claude="unknown";assertTrue(VpnEngine.serviceRecoveryIssue(h,ConnectionWatchdog.Code.SERVICE_PATH_SUSPECT,NOW));
        h.applicationFailed(NOW);assertFalse(h.retainSelectedTransport(NOW));assertFalse(VpnEngine.retainedServiceFailure(h,NOW));
    }
    @Test public void publishedRowBadgesAndProviderDiagnosticsCrossTtlTogether()throws Exception{
        long expires=NOW+SelectionPolicy.SERVICE_TTL;SelectionPolicy.Health h=active(expires);h.latency(100,expires);
        JSONObject fresh=VpnEngine.healthRow(h,"onevpn",true,null,expires);
        assertTrue(fresh.getBoolean("qualified"));assertEquals("✓",HealthDiagnostics.serviceMark(fresh,"claude"));
        long later=expires+1;h.transportVerified(later,222);JSONObject stale=VpnEngine.healthRow(h,"onevpn",true,null,later);
        assertEquals("Active",stale.getString("status"));assertFalse(stale.getBoolean("qualified"));assertTrue(stale.getBoolean("serviceChecksPending"));assertTrue(stale.getBoolean("serviceChecksStale"));
        assertFalse(stale.getBoolean("serviceChecksFailed"));assertEquals("stale",HealthDiagnostics.serviceMark(stale,"claude"));
        JSONObject summary=HealthDiagnostics.providers(new JSONArray().put(stale)).getJSONObject(0);
        assertEquals(1,summary.getInt("serviceChecksPending"));assertEquals(1,summary.getInt("serviceChecksStale"));assertEquals(0,summary.getInt("serviceNotQualified"));
        h.servicesAt=later;h.claude="unknown";JSONObject pending=VpnEngine.healthRow(h,"onevpn",true,null,later);
        assertEquals("pending",HealthDiagnostics.serviceMark(pending,"claude"));assertTrue(pending.getBoolean("serviceChecksPending"));assertFalse(pending.getBoolean("serviceChecksFailed"));
        h.claude="blocked";JSONObject failed=VpnEngine.healthRow(h,"onevpn",true,null,later);
        assertEquals("✕",HealthDiagnostics.serviceMark(failed,"claude"));assertFalse(failed.getBoolean("serviceChecksPending"));assertTrue(failed.getBoolean("serviceChecksFailed"));
        assertEquals(1,HealthDiagnostics.providers(new JSONArray().put(failed)).getJSONObject(0).getInt("serviceNotQualified"));
    }
    @Test public void selectedAsyncCheckRequiresSameProfileSelectionListenerRequiredServicesAndCancellationEpoch(){
        var first=new ConnectionWatchdog.Snapshot(4,"active",7,27890);
        var future=new CompletableFuture<ServiceChecks.Result>();List<String> required=new ArrayList<>(List.of("claude"));
        var check=new VpnEngine.SelectedServiceCheck(first,3,required,future);required.add("chatgpt");
        assertTrue(check.matches(new ConnectionWatchdog.Snapshot(4,"active",7,27890),3,List.of("claude")));
        assertFalse(check.matches(first,4,List.of("claude")));
        assertFalse(check.matches(first,3,List.of("claude","chatgpt")));
        for(var changed:List.of(new ConnectionWatchdog.Snapshot(5,"active",7,27890),new ConnectionWatchdog.Snapshot(4,"active",8,27890),new ConnectionWatchdog.Snapshot(4,"other",7,27890),new ConnectionWatchdog.Snapshot(4,"active",7,27891)))assertFalse(check.matches(changed,3,List.of("claude")));
        assertFalse(check.matches(null,3,List.of("claude")));assertSame(future,check.future);assertFalse(future.isDone());
        future.complete(new ServiceChecks.Result("ok","not-required","not-required"));assertTrue(future.isDone());
    }
    @Test public void newlyRequiredServiceIsPendingInPublishedBadgeBeforeItsFirstRefresh()throws Exception{
        SelectionPolicy.Health h=active(NOW);h.configure(3000,List.of("claude"));h.chatgpt=h.gemini="not-required";
        JSONObject before=VpnEngine.healthRow(h,"onevpn",true,null,NOW);assertEquals("—",HealthDiagnostics.serviceMark(before,"chatgpt"));
        h.configure(3000,List.of("claude","chatgpt"));JSONObject after=VpnEngine.healthRow(h,"onevpn",true,null,NOW+1);
        assertEquals("pending",HealthDiagnostics.serviceMark(after,"chatgpt"));assertEquals("—",HealthDiagnostics.serviceMark(after,"gemini"));
        assertFalse(after.getBoolean("qualified"));assertTrue(after.getBoolean("serviceChecksPending"));assertFalse(after.getBoolean("serviceChecksFailed"));
        assertTrue(h.serviceVerificationDue(NOW+1,86_400_000));
    }
}
