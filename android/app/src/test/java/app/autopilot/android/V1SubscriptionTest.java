package app.autopilot.android;

import org.json.JSONObject;
import org.json.JSONArray;
import org.junit.Test;
import java.nio.charset.StandardCharsets;
import java.net.URLEncoder;
import java.io.InputStream;
import java.math.BigDecimal;
import java.util.Base64;
import java.util.Iterator;
import java.util.List;
import static org.junit.Assert.*;

public final class V1SubscriptionTest {
    @Test public void hysteriaFingerprintIsAcceptedAsIgnoredFeedMetadata() throws Exception {
        JSONObject config = V1Subscription.parse(h2("&fp=firefox")).nodes.get(0).config;
        assertEquals("hysteria2", config.getString("type")); assertFalse(config.has("client-fingerprint")); assertFalse(config.has("fp"));
        assertFalse(config.optBoolean("skip-cert-verify"));
    }
    private static final String UUID = "12345678-1234-4234-9234-123456789abc";
    private static final String KEY = "A".repeat(43);
    private static String reality(String extra) { return "vless://" + UUID + "@reality.example:443?encryption=none&security=reality&type=tcp&sni=tls.example&fp=firefox&alpn=http%2F1.1&pbk=" + KEY + "&sid=0123&spx=%2F&flow=xtls-rprx-vision" + extra + "#Japan%20Reality"; }
    private static String h2(String extra) { return "hysteria2://p%40ss%2Bword@hy.example:443?security=tls&sni=&alpn=h3&obfs=salamander&obfs-password=fixture-obfs" + extra + "#NA-UnitedStates-Streaming-01-HY"; }
    private interface Job { void run() throws Exception; }
    private static void rejected(String code, Job job) throws Exception {
        try { job.run(); fail("Expected rejection"); } catch (ProviderException error) { assertEquals(code, error.code); assertFalse(error.getMessage().contains(UUID)); }
    }
    private static void assertJsonEquals(String path, Object expected, Object actual) throws Exception {
        if (expected instanceof JSONObject) {
            assertTrue(path, actual instanceof JSONObject);
            JSONObject left = (JSONObject) expected, right = (JSONObject) actual;
            assertEquals(path, left.length(), right.length());
            for (Iterator<String> keys = left.keys(); keys.hasNext();) {
                String key = keys.next();
                assertTrue(path + "." + key, right.has(key));
                assertJsonEquals(path + "." + key, left.get(key), right.get(key));
            }
        } else if (expected instanceof JSONArray) {
            assertTrue(path, actual instanceof JSONArray);
            JSONArray left = (JSONArray) expected, right = (JSONArray) actual;
            assertEquals(path, left.length(), right.length());
            for (int i = 0; i < left.length(); i++) assertJsonEquals(path + "[" + i + "]", left.get(i), right.get(i));
        } else if (expected instanceof Number && actual instanceof Number) {
            assertEquals(path, 0, new BigDecimal(expected.toString()).compareTo(new BigDecimal(actual.toString())));
        } else assertEquals(path, expected, actual);
    }
    @Test public void officialUrlHasExactAllowlistedAuthorityPathAndCredentialQuery() throws Exception {
        for (String host : V1Subscription.HOSTS) assertEquals("https://" + host + "/api/subscription?user=0123456789abcdef01234567", V1Subscription.validateUrl("https://" + host + ":443/api/subscription?user=0123456789abcdef01234567"));
        for (String invalid : List.of("http://softvtun.pro/api/subscription?user=0123456789abcdef01234567", "https://softvtun.pro.evil.invalid/api/subscription?user=0123456789abcdef01234567", "https://u:p@softvtun.pro/api/subscription?user=0123456789abcdef01234567", "https://softvtun.pro:444/api/subscription?user=0123456789abcdef01234567", "https://softvtun.pro/api/subscription?user=0123456789abcdef01234567#secret", "https://softvtun.pro/api/subscription?user=0123456789abcdef01234567&user=abcdef", "https://softvtun.pro/api/subscription?user=wrong", "https://softvtun.pro/api/%73ubscription?user=0123456789abcdef01234567", "https://softvtun.pro/api/subscription/?user=0123456789abcdef01234567")) rejected("INVALID_SUBSCRIPTION_URL", () -> V1Subscription.validateUrl(invalid));
    }
    @Test public void rawAndBase64UriListsPreserveHysteriaObfsPasswordEmptySniAndPortRange() throws Exception {
        String text = h2("&mport=20000-21000");
        for (String encoded : List.of(text, Base64.getEncoder().encodeToString(text.getBytes(StandardCharsets.UTF_8)), Base64.getUrlEncoder().withoutPadding().encodeToString(text.getBytes(StandardCharsets.UTF_8)))) {
            Node node = V1Subscription.parse(encoded).nodes.get(0); JSONObject config = node.config;
            assertEquals("v1vpn", node.provider); assertEquals("US", node.country); assertEquals("p@ss+word", config.getString("password")); assertEquals("20000-21000", config.getString("ports"));
            assertEquals("h3", config.getJSONArray("alpn").getString(0)); assertEquals("salamander", config.getString("obfs")); assertEquals("fixture-obfs", config.getString("obfs-password"));
            assertFalse(config.has("sni")); assertFalse(config.has("skip-cert-verify")); assertFalse(config.has("insecure"));
        }
    }
    @Test public void realityOptionsMatchNativeCoreWithoutInventingSpiderOption() throws Exception {
        JSONObject config = V1Subscription.parse(reality("")).nodes.get(0).config;
        assertTrue(config.getBoolean("tls")); assertEquals("tls.example", config.getString("servername")); assertEquals("firefox", config.getString("client-fingerprint")); assertEquals("xtls-rprx-vision", config.getString("flow"));
        assertEquals(KEY, config.getJSONObject("reality-opts").getString("public-key")); assertEquals("0123", config.getJSONObject("reality-opts").getString("short-id")); assertFalse(config.getJSONObject("reality-opts").has("spider-x"));
    }
    @Test public void websocketTlsMapsHostPathAndFingerprintAndKeepsCertificateVerification() throws Exception {
        String uri = "vless://" + UUID + "@ws.example:443?encryption=none&security=tls&type=ws&sni=&fp=firefox&host=tls.example&path=%2Fws%3Fed%3D2048#EU-Spain-01";
        Node node = V1Subscription.parse(uri).nodes.get(0); JSONObject config = node.config;
        assertEquals("ES", node.country); assertTrue(config.getBoolean("tls")); assertEquals("ws", config.getString("network")); assertFalse(config.has("servername"));
        assertEquals("/ws?ed=2048", config.getJSONObject("ws-opts").getString("path")); assertEquals("tls.example", config.getJSONObject("ws-opts").getJSONObject("headers").getString("Host")); assertFalse(config.optBoolean("skip-cert-verify"));
    }
    private static String fragmented(String label) {
        String fm = "{\"tcp\":[{\"settings\":{\"delays\":[],\"length\":\"100-200\",\"lengths\":[\"100-200\"],\"maxSplit\":\"\",\"packets\":\"1-3\"},\"type\":\"fragment\"}]}";
        return "vless://" + UUID + "@ws.example:443?encryption=none&security=tls&type=ws&sni=tls.example&fp=firefox&host=tls.example&path=%2Fws&fm="
                + URLEncoder.encode(fm, StandardCharsets.UTF_8) + "#" + label;
    }
    @Test public void measuredSyntheticCatalogPreservesFragmentationWithCountsAndNoSecrets() throws Exception {
        StringBuilder feed = new StringBuilder();
        for (int i = 0; i < 20; i++) feed.append(h2("&mport=20000-21000").replace("01-HY", i + "-HY")).append('\n');
        for (int i = 0; i < 21; i++) feed.append(reality("").replace("Japan%20Reality", "Japan%20Reality%20" + i)).append('\n');
        for (int i = 0; i < 70; i++) feed.append(fragmented("Japan-WS-" + i)).append('\n');
        V1Subscription.Result result = V1Subscription.parse(Base64.getEncoder().encodeToString(feed.toString().getBytes(StandardCharsets.UTF_8)));
        assertEquals(111, result.nodes.size()); assertEquals(0, result.skipped);
        JSONObject fragment = result.nodes.get(41).config.getJSONObject("tcp-fragment-opts");
        assertEquals("[1,3]", fragment.getJSONArray("packets").toString());
        assertEquals("[[100,200]]", fragment.getJSONArray("lengths").toString());
        assertEquals("[[0,0]]", fragment.getJSONArray("delays").toString());
        assertEquals("[0,0]", fragment.getJSONArray("max-split").toString());
        assertFalse(result.diagnostic().toString().contains(UUID)); assertFalse(result.diagnostic().toString().contains("p@ss")); assertFalse(result.diagnostic().toString().contains("hy.example"));
    }
    @Test public void fragmentationNormalizationMatchesTheSameDesktopFixtures() throws Exception {
        JSONObject fixture;
        try (InputStream in = getClass().getResourceAsStream("/v1vpn-fragmentation.json")) {
            assertNotNull("Shared fragmentation fixture must be packaged", in);
            fixture = new JSONObject(new String(in.readAllBytes(), StandardCharsets.UTF_8));
        }
        org.json.JSONArray valid = fixture.getJSONArray("valid");
        for (int i = 0; i < valid.length(); i++) {
            JSONObject item = valid.getJSONObject(i);
            Object fm = item.get("fm");
            JSONObject actual = V1Fragment.parse(fm instanceof String ? (String) fm : fm.toString());
            assertJsonEquals(item.getString("name"), item.getJSONObject("expected"), actual);
        }
        org.json.JSONArray invalid = fixture.getJSONArray("invalid");
        for (int i = 0; i < invalid.length(); i++) {
            JSONObject item = invalid.getJSONObject(i); Object fm = item.get("fm");
            try { V1Fragment.parse(fm instanceof String ? (String) fm : fm.toString()); fail(item.getString("name")); }
            catch (Exception expected) { /* Rejected before credentials can reach the core. */ }
        }
    }
    @Test public void invalidEntriesAreCountedAndCannotWeakenOrSilentlyDropOptions() throws Exception {
        String badSpider = reality("").replace("spx=%2F", "spx=%2Fprivate"), invalidTls = h2("&insecure=1"), unknown = h2("&unknown=secret"), badPort = h2("&mport=21000-20000");
        V1Subscription.Result result = V1Subscription.parse(h2("") + "\n" + badSpider + "\n" + invalidTls + "\n" + unknown + "\n" + badPort + "\n" + "trojan://password@unsupported.example:443");
        assertEquals(1, result.nodes.size()); assertEquals(5, result.skipped); assertEquals(4, result.diagnostic().getJSONObject("reasons").getInt("unsupported"));
        rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse(invalidTls)); rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse("not a feed")); rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse("\u0000"));
    }
    @Test public void malformedEncodingDuplicateQueriesAndOversizedFeedsFailClosed() throws Exception {
        for (String raw : List.of("/+4=", "abcde", "====", "A".repeat(8 * 1024 * 1024 + 1))) rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse(raw));
        rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse(h2("&sni=duplicate")));
        rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse(h2("&obfs-password=%FF")));
        rejected("INVALID_SUBSCRIPTION", () -> V1Subscription.parse((h2("") + "\n").repeat(2001)));
    }
    @Test public void englishProviderRegionsAreRecognizedWithoutSubstringFalsePositives() {
        assertEquals("ES", Node.regionOf("EU-Spain-01")); assertEquals("CH", Node.regionOf("EU-Switzerland-01")); assertEquals("US", Node.regionOf("NA-UnitedStates-Streaming-01-HY")); assertEquals("", Node.regionOf("Unmapped fixture"));
    }
}
