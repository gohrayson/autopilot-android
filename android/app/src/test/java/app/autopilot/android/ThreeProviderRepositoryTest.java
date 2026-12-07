package app.autopilot.android;

import org.json.JSONObject;
import org.junit.Test;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;
import static org.junit.Assert.*;

/** Original OneVPN API fixture plus independent V1 URL transport and Octohide. */
public final class ThreeProviderRepositoryTest {
    private static final class Fixture {
        final ProviderRepositoryTest.Fixture previous = new ProviderRepositoryTest.Fixture();
        int subscriptions; String v1Failure;
        final ProviderHttp http = new ProviderHttp() {
            @Override public JSONObject one(String path, JSONObject body, String token, String stage) throws ProviderException { return previous.http.one(path, body, token, stage); }
            @Override public JSONObject octo(Map<String,String> fields, String stage) throws ProviderException { return previous.http.octo(fields, stage); }
            @Override public String v1Subscription(String url) throws ProviderException {
                V1Subscription.validateUrl(url); subscriptions++;
                if (v1Failure != null) throw new ProviderException(v1Failure, "subscription");
                return V1ProviderRepositoryTest.uri("Singapore V1 fixture");
            }
        };
        final ProviderRepository repo = new ProviderRepository(previous.store, http, previous.time, previous.time::advance);
        void one() throws Exception { repo.login("onevpn", "fixture@example.invalid", "fixture-password", List.of()); }
        void v1() throws Exception { repo.configureV1Vpn(V1ProviderRepositoryTest.URL); }
        void octo() throws Exception { repo.login("octohide", "fixture@example.invalid", "fixture-password", List.of("MY","SG","JP")); }
    }

    @Test public void existingOneVpnVaultSurvivesStartupAndV1ConfigurationAndBothRestore() throws Exception {
        Fixture f = new Fixture(); f.one(); JSONObject savedOne = new JSONObject(f.previous.store.saved.get("onevpn").toString());
        ProviderRepository restored = new ProviderRepository(f.previous.store, f.http, f.previous.time, f.previous.time::advance);
        assertTrue(restored.status("onevpn").getBoolean("connected")); assertEquals(savedOne.toString(), f.previous.store.saved.get("onevpn").toString()); assertEquals(0, f.previous.store.deletes);
        restored.configureV1Vpn(V1ProviderRepositoryTest.URL); assertEquals(savedOne.toString(), f.previous.store.saved.get("onevpn").toString());
        ProviderRepository again = new ProviderRepository(f.previous.store, f.http, f.previous.time, f.previous.time::advance);
        assertTrue(again.status("onevpn").getBoolean("connected")); assertTrue(again.status("v1vpn").getBoolean("configured"));
        assertEquals(Set.of("onevpn","v1vpn"), again.nodes().stream().map(n->n.provider).collect(Collectors.toSet())); assertEquals(0, f.previous.store.deletes);
    }

    @Test public void allProvidersAndImportsHaveIndependentCredentialsAndRemoval() throws Exception {
        Fixture f = new Fixture(); f.one(); f.v1(); f.octo();
        f.repo.importConfig("proxies:\n  - name: Japan imported fixture\n    type: socks5\n    server: fixture.invalid\n    port: 1080\n");
        assertEquals(Set.of("onevpn","v1vpn","octohide","import"), f.repo.nodes().stream().map(n->n.provider).collect(Collectors.toSet()));
        assertTrue(f.repo.status("onevpn").getBoolean("paid")); assertFalse(f.repo.status("v1vpn").has("paid"));
        assertTrue(f.previous.store.saved.get("onevpn").getJSONObject("session").has("refreshToken")); assertTrue(f.previous.store.saved.get("v1vpn").getJSONObject("session").has("subscriptionUrl"));
        f.repo.logout("v1vpn"); assertTrue(f.repo.status("onevpn").getBoolean("connected")); assertTrue(f.repo.status("octohide").getBoolean("connected")); assertEquals(1, f.repo.status("import").getInt("nodeCount"));
        f.v1(); f.repo.logout("onevpn"); assertTrue(f.repo.status("v1vpn").getBoolean("configured")); assertTrue(f.repo.status("octohide").getBoolean("connected"));
        ProviderRepository restored = new ProviderRepository(f.previous.store, f.http, f.previous.time, f.previous.time::advance); assertFalse(restored.status("onevpn").getBoolean("connected")); assertTrue(restored.status("v1vpn").getBoolean("configured"));
    }

    @Test public void failingV1RefreshCannotBlockOneVpnOrOctohideRecovery() throws Exception {
        Fixture f = new Fixture(); f.one(); f.v1(); f.octo(); f.previous.time.advance(901000); f.v1Failure = "NETWORK_ERROR";
        int oneCalls = f.previous.http.oneCalls, octoCalls = f.previous.http.octoCalls;
        try { f.repo.refreshDue(List.of("MY","SG","JP")); fail("Expected the V1 error"); } catch (ProviderException expected) { assertEquals("NETWORK_ERROR", expected.code); }
        assertTrue(f.previous.http.oneCalls > oneCalls); assertTrue(f.previous.http.octoCalls > octoCalls); assertEquals(1, f.repo.status("v1vpn").getInt("nodeCount"));
        JSONObject recovery = f.repo.recoveryStatus(); assertEquals(3, recovery.getJSONArray("providers").length()); AccountRecoveryStatus.validate(recovery);
        String publicState = f.repo.status("onevpn").toString() + f.repo.status("v1vpn") + f.repo.status("octohide"); assertFalse(publicState.contains("fixture-password")); assertFalse(publicState.contains("refresh-1")); assertFalse(publicState.contains("0123456789abcdef01234567"));
    }
}
