package app.autopilot.android;

import org.junit.Test;
import org.json.JSONArray;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import static org.junit.Assert.*;

/** Fixture transport only: never touches a Windows account, external API, proxy or VPN. */
public class V1ProviderRepositoryTest {
    @Test public void importedSourceMetadataAndRemovalRemainDurableWithoutLosingProviderAccount()throws Exception{
        Fixture f=new Fixture();f.v1();f.repo.importConfig(proxy("Singapore portable fixture"));
        JSONObject status=f.repo.status("import");assertEquals(1,status.getInt("nodeCount"));assertEquals(f.time.now,status.getLong("lastRefresh"));assertEquals("ready",status.getString("phase"));
        f.repo.logout("import");assertEquals(0,f.repo.status("import").getInt("nodeCount"));assertEquals(0,f.repo.status("import").getLong("lastRefresh"));
        ProviderRepository restored=new ProviderRepository(f.store,f.http,f.time,f.time::advance);assertEquals(0,restored.status("import").getInt("nodeCount"));assertEquals(1,restored.status("v1vpn").getInt("nodeCount"));assertTrue(restored.status("v1vpn").getBoolean("connected"));
    }

    static final String URL = "https://www.softvtun.pro/api/subscription?user=0123456789abcdef01234567";
    static String uri(String label) { return "hysteria2://synthetic-password@fixture.invalid:443?sni=fixture.invalid&alpn=h3&obfs=salamander&obfs-password=synthetic-obfs#" + label.replace(" ", "%20"); }
    private static final String KEY = Base64.getEncoder().encodeToString(new byte[32]);
    private static String wg() { return "[Interface]\nPrivateKey=" + KEY + "\nAddress=10.0.0.2/32,fd00::2/128\nDNS=1.1.1.1\nMTU=1280\n[Peer]\nPublicKey=" + KEY + "\nEndpoint=example.test:51820\nAllowedIPs=0.0.0.0/0,::/0\nPersistentKeepalive=25\n"; }
    private static String proxy(String label) { return "proxies:\n  - name: \"" + label + "\"\n    type: vless\n    server: fixture.invalid\n    port: 443\n    uuid: fixture\n"; }
    private static void code(String expected, Throwing job) throws Exception {
        try { job.run(); fail("Expected " + expected); } catch (ProviderException error) { assertEquals(expected, error.code); }
    }
    interface Throwing { void run() throws Exception; }
    static class MemoryStore extends SecureStore {
        final Map<String, JSONObject> saved = new HashMap<>(); final List<String> loaded = new ArrayList<>();
        boolean failNonNullWrites;
        int failedWrites, deletes;
        MemoryStore() { super(); }
        @Override public JSONObject load(String name) throws ProviderException {
            loaded.add(name);
            try { JSONObject value = saved.get(name); return value == null ? null : new JSONObject(value.toString()); }
            catch (Exception ignored) { throw new ProviderException("CREDENTIAL_STORE", "restore"); }
        }
        @Override public void save(String name, JSONObject value) throws ProviderException {
            if (value != null && failNonNullWrites) { failedWrites++; throw new ProviderException("CREDENTIAL_STORE", "session-save"); }
            if (value == null) deletes++;
            try { if (value == null) saved.remove(name); else saved.put(name, new JSONObject(value.toString())); }
            catch (Exception ignored) { throw new ProviderException("CREDENTIAL_STORE", "session-save"); }
        }
    }
    static final class Time implements ProviderRepository.Clock {
        long now = 1700000000000L;
        @Override public long now() { return now; }
        void advance(long ms) { now += ms; }
    }
    static final class FixtureHttp extends ProviderHttp {
        final Time time; final MemoryStore store;
        int v1Calls, octoCalls, exports, failExportAt;
        String label = "Japan fixture", failV1Code, failExportCode = "REQUEST_LIMIT_LONG";
        boolean octoPaid = true, octoAuth = true;
        CountDownLatch blockEntered, release;
        final List<Long> exportTimes = new ArrayList<>();
        final Map<String, Long> initTimes = new HashMap<>(), regionTimes = new HashMap<>();
        FixtureHttp(Time time, MemoryStore store) { this.time = time; this.store = store; }
        String response; Runnable duringFetch;
        @Override public String v1Subscription(String url) throws ProviderException {
            v1Calls++;
            try {
                V1Subscription.validateUrl(url);
                if (blockEntered != null) { blockEntered.countDown(); if (!release.await(3, TimeUnit.SECONDS)) throw new Exception(); }
                if (duringFetch != null) { Runnable next = duringFetch; duringFetch = null; next.run(); }
                if (failV1Code != null) throw new ProviderException(failV1Code, "subscription");
                return response != null ? response : uri(label);
            } catch (ProviderException error) { throw error; }
            catch (Exception ignored) { throw new ProviderException("INVALID_RESPONSE", "subscription"); }
        }
        @Override public JSONObject octo(Map<String, String> form, String stage) throws ProviderException {
            octoCalls++;
            try {
                String action = form.containsKey("action") ? form.get("action") : form.get("action[0]");
                String device = form.get("id"); long timestamp = time.now / 1000;
                assertEquals("v2.250", form.get("client_version")); assertEquals("Android", form.get("os"));
                assertEquals(16, form.get("requestid").length());
                JSONObject result = ProviderRepository.object("timestamp", timestamp, "authenticated", octoAuth ? 1 : 0, "replyid", "2");
                switch (action) {
                    case "init": result.put("profile", 1).put("init", 1); initTimes.put(device, timestamp); break;
                    case "login": result.put("sid", "fixture-sid").put("profile_id", 1).put("shared", 0).put("authenticated", 1); break;
                    case "info": result.put("vip", octoPaid).put("subscription_end", time.now / 1000 + 86400).put("profile_id", 1).put("username", "fixture@example.invalid").put("shared", 0).put("activated", true)
                            .put("cfg", ProviderRepository.object("export_expire_unused", 1800, "export_expire_inactive", 1800)); break;
                    case "regions":
                        JSONArray rows = new JSONArray(); String[] countries = {"MY", "SG", "JP", "DE", "HK", "US"};
                        for (int i = 0; i < countries.length; i++) rows.put(ProviderRepository.object("id", i + 1, "name", "Region " + countries[i], "country_code", countries[i], "android", 1, "f", 0, "v", 1));
                        result.put("replyid", ProviderRepository.replyId(device, timestamp)).put("list", rows); regionTimes.put(device, timestamp); break;
                    case "configexport":
                        exports++; exportTimes.add(time.now);
                        if (exports == failExportAt) return ProviderRepository.object("error", failExportCode, "code", 1800);
                        assertEquals(ProviderRepository.platformId(initTimes.get(device)), form.get("platformid"));
                        assertEquals(ProviderRepository.configId(device, initTimes.get(device), regionTimes.get(device)), form.get("configid"));
                        result.put("region", form.get("region")).put("address", "10.0.0.2").put("text", wg()); break;
                    default: throw new Exception();
                }
                return ProviderRepository.object(action, result);
            } catch (ProviderException error) { throw error; }
            catch (Exception ignored) { throw new ProviderException("INVALID_RESPONSE", stage); }
        }
    }
    static final class Fixture {
        final MemoryStore store = new MemoryStore(); final Time time = new Time();
        final FixtureHttp http = new FixtureHttp(time, store);
        final ProviderRepository repo = new ProviderRepository(store, http, time, time::advance);
        void v1() throws Exception { repo.configureV1Vpn(URL); }
        void octo() throws Exception { repo.login("octohide", "fixture@example.invalid", "fixture-password", List.of("MY", "SG", "JP", "DE")); }
    }

    @Test public void officialCryptoAndSignatureVectorsMatchDesktop() throws Exception {
        assertEquals("0f4fd01a", ProviderRepository.replyId("0123456789abcdef", 1700000000));
        assertEquals("f95baa", ProviderRepository.platformId(1700000000));
        assertEquals("5292e0b2", ProviderRepository.configId("0123456789abcdef", 1700000000, 1700000001));
        assertTrue(ProviderRepository.evenReply("7ffffffffffffffe")); assertFalse(ProviderRepository.evenReply("8000000000000000")); assertFalse(ProviderRepository.evenReply("3"));
    }



    @Test public void wireGuardImportValidatesKeysEndpointsAddressAndRejectsHooks() throws Exception {
        Node node = NodeParser.wireguard(wg(), "Fixture", "MY", "octohide");
        assertEquals("MY", node.country); assertEquals("example.test", node.config.getString("server")); assertEquals("fd00::2", node.config.getString("ipv6"));
        assertEquals(2, node.config.getJSONArray("allowed-ips").length());
        code("IMPORT_INVALID", () -> NodeParser.wireguard(wg() + "PostUp=execute\n", "Fixture", null, "import"));
        code("IMPORT_INVALID", () -> NodeParser.wireguard(wg().replace("10.0.0.2/32", "010.0.0.2/32"), "Fixture", null, "import"));
        code("IMPORT_INVALID", () -> NodeParser.wireguard(wg().replace("51820", "70000"), "Fixture", null, "import"));
    }

    @Test public void importsDoNotApplyRootDirectivesAndRejectUnsafeYaml() throws Exception {
        Fixture f = new Fixture();
        f.repo.importConfig("mixed-port: 1\nrules: [MATCH,DIRECT]\n" + proxy("Japan fixture"));
        assertEquals(1, f.repo.nodes().size()); assertFalse(f.repo.nodes().get(0).config.has("rules"));
        code("IMPORT_INVALID", () -> f.repo.importConfig("!!java.lang.Runtime {}"));
        assertEquals(1, f.repo.nodes().size());
        f.repo.importConfig("# Exported client configuration\n\n" + wg().replace("[Interface]", "[interface]"));
        assertEquals("wireguard", f.repo.nodes().get(0).config.getString("type"));
    }









    @Test public void octohideAcceptsDecimalRegionAndCanonicalReplyChecks() throws Exception {
        JSONObject export = ProviderRepository.object("timestamp", 1700000000, "authenticated", 1, "replyid", "2", "region", "36", "address", "10.0.0.2", "text", wg());
        assertEquals(36, ProviderRepository.parseOctoSection("configexport", export).getInt("region"));
        export.put("region", "036"); code("INVALID_RESPONSE", () -> ProviderRepository.parseOctoSection("configexport", export));
        export.put("region", 36).put("authenticated", "1"); code("INVALID_RESPONSE", () -> ProviderRepository.parseOctoSection("configexport", export));
    }

    @Test public void octohideKeepsThreeStableExportsAndHonoursGapAndPriorityChanges() throws Exception {
        Fixture f = new Fixture(); f.octo();
        assertEquals(3, f.http.exports); assertEquals(3, f.repo.nodes().size());
        assertTrue(f.http.exportTimes.get(1) - f.http.exportTimes.get(0) >= 1500);
        assertTrue(f.http.exportTimes.get(2) - f.http.exportTimes.get(1) >= 1500);
        int calls = f.http.octoCalls; f.repo.refresh("octohide", List.of("MY", "SG", "JP", "DE")); assertEquals(calls, f.http.octoCalls);
        f.time.advance(61000); f.repo.refresh("octohide", List.of("MY", "SG", "JP", "DE")); assertEquals(3, f.http.exports);
        f.time.advance(61000); f.repo.refresh("octohide", List.of("DE", "MY", "SG"));
        assertEquals(4, f.http.exports); assertEquals(List.of("DE", "MY", "SG"), f.repo.nodes().stream().map(n -> n.country).toList());
        assertFalse(f.store.saved.get("octohide").toString().contains("fixture-password"));
    }

    @Test public void octohideStopsOnFirstFailureKeepsPartialsAndPersistsCooldownAcrossLogout() throws Exception {
        Fixture f = new Fixture(); f.http.failExportAt = 2; code("RATE_LIMITED", f::octo);
        assertEquals(2, f.http.exports); assertEquals(1, f.repo.nodes().size());
        long deadline = f.repo.status("octohide").getLong("retryAt"); assertTrue(deadline >= f.time.now + 1700000);
        int calls = f.http.octoCalls;
        f.repo.refresh("octohide", List.of("MY")); assertEquals(calls, f.http.octoCalls);
        f.repo.logout("octohide"); assertEquals(0, f.repo.nodes().size());
        ProviderRepository restored = new ProviderRepository(f.store, f.http, f.time, f.time::advance);
        code("RATE_LIMITED", () -> restored.login("octohide", "fixture@example.invalid", "new-password", List.of()));
        assertEquals(calls, f.http.octoCalls); assertFalse(f.store.saved.get("octohide").toString().contains("fixture-sid"));
        assertEquals(deadline, restored.status("octohide").getLong("retryAt"));
    }

    @Test public void octohideRevokedEntitlementClearsExportsWhileExpiredSessionKeepsValidCachedExports() throws Exception {
        Fixture f = new Fixture(); f.octo(); f.http.octoAuth = false; f.time.advance(301000);
        code("AUTH_REQUIRED", () -> f.repo.refresh("octohide", List.of()));
        assertEquals(3, f.repo.nodes().size()); assertFalse(f.repo.status("octohide").getBoolean("connected"));
        int calls = f.http.octoCalls; f.time.advance(301000); f.repo.refreshDue(List.of()); assertEquals(calls, f.http.octoCalls);
        Fixture revoked = new Fixture(); revoked.octo(); revoked.http.octoPaid = false; revoked.time.advance(301000);
        code("VIP_REQUIRED", () -> revoked.repo.refresh("octohide", List.of())); assertEquals(0, revoked.repo.nodes().size());
    }

    @Test public void dueRefreshContinuesOtherProviderAfterV1VpnFailure() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.octo();
        f.time.advance(901000); f.http.failV1Code = "NETWORK_ERROR";
        int oldExports = f.http.exports;
        code("NETWORK_ERROR", () -> f.repo.refreshDue(List.of("MY", "SG", "JP")));
        assertEquals(oldExports + 3, f.http.exports); assertEquals("ready", f.repo.status("octohide").getString("phase"));
    }

    @Test public void uiSnapshotsRemainReadableWhileLoginNetworkIsBlocked() throws Exception {
        Fixture f = new Fixture(); f.http.blockEntered = new CountDownLatch(1); f.http.release = new CountDownLatch(1);
        Thread worker = new Thread(() -> { try { f.v1(); } catch (Exception ignored) { } }); worker.start();
        assertTrue(f.http.blockEntered.await(2, TimeUnit.SECONDS));
        try {
            assertFalse(f.repo.status("v1vpn").getBoolean("configured")); assertTrue(f.repo.nodes().isEmpty());
            assertEquals("configuring", f.repo.status("v1vpn").getString("phase"));
        } finally { f.http.release.countDown(); worker.join(2000); }
        assertFalse(worker.isAlive()); assertEquals(1, f.repo.nodes().size());
    }

    @Test public void diagnosticsDropUnknownUpstreamTextAndParseRetryAfter() throws Exception {
        for (Object unknown : Arrays.asList("secret-server-token-xyz", "SECRET_SERVER_TOKEN", "NO_SERVERS\nsecret", "no_servers", 12345,
                ProviderRepository.object("token", "secret-server-token-xyz"))) {
            try { ProviderRepository.checkOctoError(ProviderRepository.object("error", unknown, "code", 50), "account", 1700000000000L); fail(); }
            catch (ProviderException error) {
                assertEquals("PROVIDER_ERROR", error.code); assertNull(error.providerCode); assertEquals(0, error.retryAt);
                JSONObject diagnostic = error.diagnostic("octohide", "refresh", 1);
                assertFalse(diagnostic.has("providerCode")); assertFalse(diagnostic.toString().contains("secret-server-token"));
            }
        }
        assertEquals(1700000120000L, ProviderHttp.retryAt("120", 1700000000000L, 86400));
        assertEquals(1700086400000L, ProviderHttp.retryAt("9999999999", 1700000000000L, 86400));
    }

    @Test public void officialOctohideErrorsKeepExactSafeCodesWithoutInventingRemediesOrDeadlines() throws Exception {
        for (String providerCode : Arrays.asList("SERVICE_UNAVAILABLE", "API_RESPONSE_NULL", "PASSWORD_TOO_SIMPLE", "TOKEN_APPLE_SUBSCRIPTION",
                "TOKEN_UNLIMITED_SUBSCRIPTION", "CODE_EXPIRED_ACTIVATE_ACCOUNT", "CODE_EXPIRED_CHANGE_USERNAME", "ALREADY_REGISTERED",
                "VPN_START_ERROR", "SERVICE_NOT_FOUND", "INVALID_SERVICE", "NOPUBLICIP", "SYSTEM_ERROR", "CLIENT_CERTIFICATE_ERROR",
                "INTEGRITY_CHECK_ERROR", "FAILED_TO_CREATE", "IP_SEARCH_FAILED", "CREATE_ERROR", "INVALID_ID_FORMAT", "CLIENT_NOT_FOUND",
                "INVALID_CREDENTIALS_FORMAT", "TOKEN_EXPIRED", "USERNAME_TOO_LONG", "USERNAME_NOT_EMAIL", "REGION_NOT_FOUND", "UNKNOWN_ACTION",
                "NO_AGREEMENT", "PASSWORD_TOO_WEAK", "ERROR_VPN_CONNECTION_LOST", "APP_NO_NETWORK", "NOT_REGISTERED", "PASSWORD_TOO_SHORT",
                "TOKEN_UNKNOWN", "EMPTY_RESPONSE", "FORBIDDEN", "LOGIN_LIMIT", "USERNAME_NOT_SET", "NEW_USERNAME_NOT_EMAIL", "TOKEN_USED",
                "UNSUPPORTED_SERVICE", "CODE_EXPIRED", "UNKNOWN_REDEEM_TYPE", "SERVER_ERROR", "BAD_ACTION", "INVALID_DEACTIVATION_ID",
                "USERNAME_TAKEN", "INVALID_USERNAME_FORMAT", "NO_SERVERS", "ERROR_GETTING_CONFIGURATION", "MISSING_ACTION", "TOKEN_LIMIT",
                "TOKEN_INVALID")) {
            try { ProviderRepository.checkOctoError(ProviderRepository.object("error", providerCode, "code", 1800), "config-export", 1700000000000L); fail(providerCode); }
            catch (ProviderException error) {
                assertEquals(providerCode, "PROVIDER_ERROR", error.code); assertEquals(providerCode, error.providerCode);
                assertEquals(providerCode, 0, error.retryAt); assertEquals("config-export", error.stage);
                assertEquals(providerCode, error.diagnostic("octohide", "refresh", 1).getString("providerCode"));
            }
        }
    }

    @Test public void officialOctohideRecoveryAndRequestLimitCodesUseExistingSafeActions() throws Exception {
        for (String[] mapping : new String[][] {
                {"INVALID_REPLY_ID", "BAD_REPLY_ID"}, {"MAX_ACTIVATED_LIMIT", "DEVICE_LIMIT"},
                {"REQUEST_LIMIT_SEND_ACTIVATION_CODE", "RATE_LIMITED"}, {"REQUEST_LIMIT_ACTIVATE_ACCOUNT", "RATE_LIMITED"},
                {"REQUEST_LIMIT_LONG", "RATE_LIMITED"}, {"REQUEST_LIMIT", "RATE_LIMITED"}, {"REQUEST_LIMIT_SHORT", "RATE_LIMITED"}}) {
            try { ProviderRepository.checkOctoError(ProviderRepository.object("error", mapping[0], "code", 1800), "config-export", 1700000000000L); fail(mapping[0]); }
            catch (ProviderException error) {
                assertEquals(mapping[0], mapping[1], error.code); assertEquals(mapping[0], error.providerCode);
                boolean documentedWait = Arrays.asList("REQUEST_LIMIT_LONG", "REQUEST_LIMIT_SEND_ACTIVATION_CODE", "REQUEST_LIMIT_ACTIVATE_ACCOUNT").contains(mapping[0]);
                assertEquals(mapping[0], documentedWait ? 1700001800000L : 0, error.retryAt);
            }
        }
        for (Object invalidWait : Arrays.asList(-1, 0, "1800", 1.5, 365L * 86400 + 1, JSONObject.NULL)) {
            try { ProviderRepository.checkOctoError(ProviderRepository.object("error", "REQUEST_LIMIT_ACTIVATE_ACCOUNT", "code", invalidWait), "account", 1700000000000L); fail(); }
            catch (ProviderException error) { assertEquals("RATE_LIMITED", error.code); assertEquals(0, error.retryAt); }
        }
    }

    @Test public void rejectedOctohideExportPublishesOriginalProviderCodeAndStillStopsAndCoolsDown() throws Exception {
        Fixture f = new Fixture(); f.http.failExportAt = 2; f.http.failExportCode = "NO_SERVERS";
        code("PROVIDER_ERROR", f::octo);
        assertEquals(2, f.http.exports); assertEquals(1, f.repo.nodes().size());
        JSONObject status = f.repo.status("octohide");
        assertEquals("NO_SERVERS", status.getJSONObject("lastDiagnostic").getString("providerCode"));
        assertEquals("config-export", status.getJSONObject("lastDiagnostic").getString("stage"));
        assertTrue(status.getLong("retryAt") >= f.time.now + 300000);
        int calls = f.http.octoCalls; f.repo.refresh("octohide", List.of("MY")); assertEquals(calls, f.http.octoCalls);
        ProviderRepository restored = new ProviderRepository(f.store, f.http, f.time, f.time::advance);
        assertEquals("NO_SERVERS", restored.status("octohide").getJSONObject("lastDiagnostic").getString("providerCode"));
        restored.refresh("octohide", List.of("MY")); assertEquals(calls, f.http.octoCalls);
    }

    @Test public void failedOctohideRenewalTargetsOneExportAndSurvivesCooldownRestart() throws Exception {
        Fixture f = new Fixture(); f.octo();
        String failed = f.repo.nodes().stream().filter(n -> n.country.equals("MY")).findFirst().orElseThrow().name;
        f.time.advance(61000); f.repo.refreshFailedNodes(List.of(failed), List.of("MY", "SG", "JP"));
        assertEquals(3, f.http.exports); // Latest successful export attempt is less than two minutes old.
        assertEquals(1, f.store.saved.get("octohide").getJSONArray("failedRegions").length());
        ProviderRepository restored = new ProviderRepository(f.store, f.http, f.time, f.time::advance);
        f.time.advance(61000); restored.refreshDue(List.of("MY", "SG", "JP"));
        assertEquals(4, f.http.exports);
        assertEquals(0, f.store.saved.get("octohide").getJSONArray("failedRegions").length());
        restored.refreshFailedNodes(List.of(failed), List.of("MY", "SG", "JP"));
        assertEquals(4, f.http.exports);
        f.time.advance(121000); restored.refreshDue(List.of("MY", "SG", "JP"));
        assertEquals(5, f.http.exports); // The other healthy, fresh regions were not renewed.
    }

    @Test public void combinedPublishedNamesAreUniqueAndRestoreDeterministically() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.repo.importConfig(proxy("V1VPN | Japan fixture"));
        List<Node> nodes = f.repo.nodes();
        assertEquals(2, nodes.size()); assertEquals("V1VPN | Japan fixture", nodes.get(0).name);
        assertEquals("V1VPN | Japan fixture [import]", nodes.get(1).name);
        assertEquals("import", nodes.get(1).provider); assertEquals("JP", nodes.get(1).country);
        assertEquals("V1VPN | Japan fixture [import]", nodes.get(1).config.getString("name"));
        assertEquals("V1VPN | Japan fixture", f.store.saved.get("import").getJSONArray("nodes").getJSONObject(0).getJSONObject("config").getString("name"));
        ProviderRepository restored = new ProviderRepository(f.store, f.http, f.time, f.time::advance);
        assertEquals(nodes.stream().map(n -> n.name).toList(), restored.nodes().stream().map(n -> n.name).toList());
    }



    @Test public void logoutDeletesObsoleteVaultIfKeystoreWriteFails() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.store.failNonNullWrites = true;
        code("CREDENTIAL_STORE", () -> f.repo.logout("v1vpn"));
        assertTrue(f.repo.nodes().isEmpty()); assertFalse(f.store.saved.containsKey("v1vpn"));
        assertTrue(new ProviderRepository(f.store, f.http, f.time, f.time::advance).nodes().isEmpty());
    }

    @Test public void changingCountriesProtectsActiveExportAndNeverExportsAImmediatelyDiscardedFourthTier() throws Exception {
        Fixture f = new Fixture(); f.octo();
        f.repo.currentNodeName = f.repo.nodes().stream().filter(n -> n.country.equals("JP")).findFirst().orElseThrow().name;
        List<String> preferred = List.of("DE", "US", "MY", "SG", "JP");
        f.time.advance(61000); f.repo.refresh("octohide", preferred);
        assertEquals(5, f.http.exports); assertEquals(List.of("DE", "US", "JP"), f.repo.nodes().stream().map(n -> n.country).toList());
        f.time.advance(61000); f.repo.refresh("octohide", preferred); assertEquals(5, f.http.exports);
        f.repo.currentNodeName = f.repo.nodes().stream().filter(n -> n.country.equals("DE")).findFirst().orElseThrow().name;
        f.time.advance(61000); f.repo.refresh("octohide", preferred);
        assertEquals(6, f.http.exports); assertEquals(List.of("DE", "US", "MY"), f.repo.nodes().stream().map(n -> n.country).toList());
    }

    @Test public void v1StatusIsSecretFreeAndHasNoInventedBillingFields() throws Exception {
        Fixture f = new Fixture(); f.v1(); int calls = f.http.v1Calls;
        JSONObject status = f.repo.status("v1vpn"); assertTrue(status.getBoolean("configured")); assertTrue(status.getBoolean("connected"));
        assertEquals(f.time.now, status.getLong("lastRefresh")); assertEquals(1, status.getInt("nodeCount"));
        assertFalse(status.has("paid")); assertFalse(status.has("subscriptionEnd")); assertFalse(status.toString().contains("0123456789abcdef"));
        assertFalse(status.toString().contains("synthetic-password")); status.put("nodeCount", 999); assertEquals(1, f.repo.status("v1vpn").getInt("nodeCount")); assertEquals(calls, f.http.v1Calls);
        assertEquals(URL, f.store.saved.get("v1vpn").getJSONObject("session").getString("subscriptionUrl"));
    }
    @Test public void changedUrlIsTransactionalOnNetworkParseAndStorageFailure() throws Exception {
        Fixture f = new Fixture(); f.v1(); String old = f.repo.nodes().get(0).id;
        String replacement = URL.replace("0123456789abcdef01234567", "abcdef0123456789abcdef01");
        f.http.failV1Code = "NETWORK_ERROR"; code("NETWORK_ERROR", () -> f.repo.configureV1Vpn(replacement));
        assertEquals(old, f.repo.nodes().get(0).id); assertEquals(URL, f.store.saved.get("v1vpn").getJSONObject("session").getString("subscriptionUrl"));
        f.http.failV1Code = null; f.http.response = "vless://malformed"; code("INVALID_SUBSCRIPTION", () -> f.repo.configureV1Vpn(replacement));
        assertEquals(old, f.repo.nodes().get(0).id);
        f.http.response = uri("Singapore replacement"); f.store.failNonNullWrites = true; code("CREDENTIAL_STORE", () -> f.repo.configureV1Vpn(replacement));
        assertEquals(old, f.repo.nodes().get(0).id); f.store.failNonNullWrites = false; f.time.advance(61000); f.http.response = null; f.repo.refreshDue(List.of());
        assertEquals(URL, f.store.saved.get("v1vpn").getJSONObject("session").getString("subscriptionUrl"));
        f.repo.configureV1Vpn(replacement); assertEquals(replacement, f.store.saved.get("v1vpn").getJSONObject("session").getString("subscriptionUrl"));
    }
    @Test public void removalDuringFetchCannotResurrectNodesOrSubscriptionUrl() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.http.duringFetch = () -> { try { f.repo.logout("v1vpn"); } catch (Exception error) { throw new AssertionError(error); } };
        code("ABORTED", () -> f.repo.refresh("v1vpn", List.of()));
        assertFalse(f.repo.status("v1vpn").getBoolean("configured")); assertTrue(f.repo.nodes().isEmpty());
        assertTrue(f.store.saved.get("v1vpn").isNull("session")); assertTrue(new ProviderRepository(f.store, f.http, f.time, f.time::advance).nodes().isEmpty());
    }
    @Test public void failedRefreshKeepsLastGoodCatalogAcrossRestartAndPersistsIndependentRetry() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.octo(); String old = f.repo.nodes().get(0).id; f.http.failV1Code = "SUBSCRIPTION_UNAVAILABLE";
        code("SUBSCRIPTION_UNAVAILABLE", () -> f.repo.refresh("v1vpn", List.of())); assertEquals(old, f.repo.nodes().get(0).id);
        ProviderRepository restored = new ProviderRepository(f.store, f.http, f.time, f.time::advance); assertEquals(old, restored.nodes().get(0).id);
        assertTrue(restored.status("v1vpn").getLong("retryAt") > f.time.now); assertTrue(restored.status("octohide").getBoolean("connected"));
    }
    @Test public void unsupportedCountsSurviveRestoreWithoutLeakingEntries() throws Exception {
        Fixture f = new Fixture(); f.http.response = uri("Japan supported") + "\n" + "trojan://secret@host.invalid:443#secret"; f.v1();
        JSONObject status = f.repo.status("v1vpn"); assertEquals(1, status.getInt("skippedCount")); assertEquals(1, status.getJSONObject("skipReasons").getInt("unsupported"));
        assertFalse(status.toString().contains("secret@")); assertEquals(1, new ProviderRepository(f.store, f.http, f.time, f.time::advance).status("v1vpn").getInt("skippedCount"));
    }
    @Test public void secureStoreIdentifierAllowsBoundedDigitProviderButRejectsPaths() {
        assertTrue(SecureStore.validIdentifier("v1vpn")); assertTrue(SecureStore.validIdentifier("octohide"));
        for (String value : List.of("", "../v1vpn", "V1VPN", "1v", "v1vpn.enc", "a".repeat(25))) assertFalse(SecureStore.validIdentifier(value));
    }

    @Test public void explicitUrlChangeHonorsProviderRateLimitWithoutBlockingOctohide() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.http.failV1Code = "RATE_LIMITED"; code("RATE_LIMITED", () -> f.repo.refresh("v1vpn", List.of()));
        int calls = f.http.v1Calls; code("RATE_LIMITED", () -> f.repo.configureV1Vpn(URL.replace("0123456789abcdef01234567", "abcdef0123456789abcdef01"))); assertEquals(calls, f.http.v1Calls);
        f.octo(); assertTrue(f.repo.status("octohide").getBoolean("connected"));
    }
    @Test public void concurrentRemovalInvalidatesBlockedConfigurationAndPendingFailureWrites() throws Exception {
        Fixture f = new Fixture(); f.v1(); f.http.blockEntered = new CountDownLatch(1); f.http.release = new CountDownLatch(1);
        java.util.concurrent.atomic.AtomicReference<String> outcome = new java.util.concurrent.atomic.AtomicReference<>();
        Thread worker = new Thread(() -> { try { f.repo.configureV1Vpn(URL); outcome.set("COMMITTED"); } catch (ProviderException failure) { outcome.set(failure.code); } }); worker.start();
        assertTrue(f.http.blockEntered.await(2, TimeUnit.SECONDS)); f.repo.logout("v1vpn"); f.http.release.countDown(); worker.join(2000); assertEquals("ABORTED", outcome.get()); assertTrue(f.repo.nodes().isEmpty()); assertTrue(f.store.saved.get("v1vpn").isNull("session"));
        f.http.blockEntered = null; f.v1(); f.store.failNonNullWrites = true; f.http.failV1Code = "NETWORK_ERROR";
        code("CREDENTIAL_STORE", () -> f.repo.refresh("v1vpn", List.of())); code("CREDENTIAL_STORE", () -> f.repo.logout("v1vpn"));
        f.store.failNonNullWrites = false; f.http.failV1Code = null; int calls = f.http.v1Calls; f.time.advance(61000); f.repo.refreshDue(List.of()); assertEquals(calls, f.http.v1Calls); assertTrue(f.store.saved.get("v1vpn").isNull("session"));
    }
}
