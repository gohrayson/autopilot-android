package app.autopilot.android;

import org.json.JSONObject;
import org.junit.Test;
import javax.net.ssl.HttpsURLConnection;
import javax.net.ssl.SSLHandshakeException;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.cert.Certificate;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

/** Production ProviderHttp through owned in-memory HTTPS connections; never contacts a provider. */
public final class ProviderHttpFailoverTest {
    private static final String PATH = "/api/user/client-info";
    private static class Connection extends HttpsURLConnection {
        int status = 200, disconnects, connects;
        byte[] bytes = "{\"fixture\":true}".getBytes(StandardCharsets.UTF_8);
        IOException connectFailure, responseFailure, bodyFailure;
        final ByteArrayOutputStream posted = new ByteArrayOutputStream();
        CountDownLatch entered, released;
        Connection(URL url) { super(url); }
        @Override public void connect() throws IOException { connects++; if (connectFailure != null) throw connectFailure; }
        @Override public int getResponseCode() throws IOException {
            if (entered != null) {
                entered.countDown();
                try { if (!released.await(2, TimeUnit.SECONDS)) throw new IOException("fixture release timed out"); }
                catch (InterruptedException error) { Thread.currentThread().interrupt(); throw new IOException(error); }
            }
            if (responseFailure != null) throw responseFailure;
            return status;
        }
        @Override public OutputStream getOutputStream() { return posted; }
        @Override public InputStream getInputStream() throws IOException {
            if (bodyFailure != null) throw bodyFailure;
            return new ByteArrayInputStream(bytes);
        }
        @Override public long getContentLengthLong() { return bytes.length; }
        @Override public String getHeaderField(String key) { return key.equalsIgnoreCase("Retry-After") ? "60" : null; }
        @Override public void disconnect() { disconnects++; if (released != null) released.countDown(); }
        @Override public boolean usingProxy() { return false; }
        @Override public String getCipherSuite() { return "fixture"; }
        @Override public Certificate[] getLocalCertificates() { return null; }
        @Override public Certificate[] getServerCertificates() { return null; }
    }
    private static class Fixture {
        final List<Connection> opened = new ArrayList<>();
        final List<URL> urls = new ArrayList<>();
        final Queue<java.util.function.Consumer<Connection>> steps = new ArrayDeque<>();
        final AtomicLong time = new AtomicLong(1000000000L);
        ProviderHttp http;
        Fixture() { this(20000); }
        Fixture(long timeoutMs) { this(timeoutMs, new OneVpnIdentity()); }
        Fixture(OneVpnIdentity identity) { this(20000, identity); }
        Fixture(long timeoutMs, OneVpnIdentity identity) {
            http = new ProviderHttp(url -> {
                urls.add(url); Connection connection = new Connection(url); opened.add(connection);
                if (!steps.isEmpty()) steps.remove().accept(connection);
                return connection;
            }, time::get, timeoutMs, identity);
        }
        void step(java.util.function.Consumer<Connection> action) { steps.add(action); }
        JSONObject get() throws ProviderException { return http.one(PATH, null, "synthetic-access", "account"); }
    }
    private interface Job { void run() throws Exception; }
    private static ProviderException failure(String code, Job job) throws Exception {
        try { job.run(); fail("Expected " + code); return null; }
        catch (ProviderException error) { assertEquals(code, error.code); return error; }
    }
    private static OneVpnIdentity identity() {
        return new OneVpnIdentity(() -> new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"));
    }
    private static void identityHeaders(Connection connection) {
        for (Map.Entry<String, String> header : OneVpnIdentityTest.expected().entrySet())
            assertEquals(header.getKey(), header.getValue(), connection.getRequestProperty(header.getKey()));
        assertEquals("application/json", connection.getRequestProperty("Accept"));
    }
    private static JSONObject encryptedFixture() throws Exception {
        byte[] iv = new byte[16]; Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec("x9Kp2mNv7QwTr4Yb8FjHs6DcAeLg0UiZ".getBytes(StandardCharsets.UTF_8), "AES"), new IvParameterSpec(iv));
        String yaml = "proxies:\n  - name: Japan identity fixture\n    type: vless\n    server: fixture.invalid\n    port: 443\n    uuid: 12345678-1234-4234-9234-123456789abc\n";
        return new JSONObject().put("iv", Base64.getEncoder().encodeToString(iv)).put("data", Base64.getEncoder().encodeToString(cipher.doFinal(yaml.getBytes(StandardCharsets.UTF_8))));
    }
    @Test public void exactAndroidIdentityReachesAllAllowedPathsAndEveryFailoverOrigin() throws Exception {
        for (String path : Arrays.asList("/api/auth/login", "/api/auth/refresh", "/api/user/client-info", "/api/user/subscription/encrypted")) {
            for (int failures = 0; failures < ProviderHttp.oneOrigins().size(); failures++) {
                AtomicInteger reads = new AtomicInteger();
                Fixture f = new Fixture(new OneVpnIdentity(() -> { reads.incrementAndGet(); return new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"); }));
                for (int i = 0; i < failures; i++) f.step(c -> c.connectFailure = new ConnectException("fixture before send"));
                JSONObject body = path.endsWith("/login") ? new JSONObject().put("email", "fixture@example.invalid").put("password", "synthetic-password").put("appId", "android_app")
                        : path.endsWith("/refresh") ? new JSONObject().put("refreshToken", "synthetic-refresh") : null;
                f.http.one(path, body, body == null ? "synthetic-access" : null, "identity-fixture");
                assertEquals(failures + 1, f.opened.size()); assertEquals(1, reads.get());
                for (int i = 0; i < f.opened.size(); i++) {
                    Connection connection = f.opened.get(i); identityHeaders(connection);
                    assertEquals(ProviderHttp.oneOrigins().get(i) + path, connection.getURL().toString());
                    assertEquals(body == null ? "GET" : "POST", connection.getRequestMethod());
                    assertEquals(body == null ? "Bearer synthetic-access" : null, connection.getRequestProperty("Authorization"));
                    Set<String> expectedHeaders = new HashSet<>(OneVpnIdentityTest.expected().keySet()); expectedHeaders.add("Accept");
                    expectedHeaders.add(body == null ? "Authorization" : "Content-Type");
                    assertEquals(expectedHeaders, connection.getRequestProperties().keySet());
                    assertFalse(connection.getInstanceFollowRedirects());
                    assertSame(HttpsURLConnection.getDefaultSSLSocketFactory(), connection.getSSLSocketFactory());
                    assertSame(HttpsURLConnection.getDefaultHostnameVerifier(), connection.getHostnameVerifier());
                    if (body != null) assertEquals("application/json", connection.getRequestProperty("Content-Type"));
                    assertEquals(i < failures || body == null ? "" : body.toString(), connection.posted.toString("UTF-8"));
                }
            }
        }
    }
    @Test public void repositoryLoginRotationAndAuthenticatedGetsKeepIdentityAndExactAndroidAppId() throws Exception {
        Fixture f = new Fixture(identity()); ProviderRepositoryTest.Time clock = new ProviderRepositoryTest.Time();
        ProviderRepositoryTest.MemoryStore store = new ProviderRepositoryTest.MemoryStore();
        ProviderRepository repository = new ProviderRepository(store, f.http, clock, clock::advance);
        String login = new JSONObject().put("accessToken", "first-access").put("refreshToken", "first-refresh").put("deviceId", "fixture-device").put("expiresIn", 900).toString();
        String rotated = new JSONObject().put("accessToken", "rotated-access").put("refreshToken", "rotated-refresh").put("deviceId", "fixture-device").put("expiresIn", 900).toString();
        String account = new JSONObject().put("status", "success").put("user", new JSONObject().put("email", "fixture@example.invalid").put("isBanned", false).put("expireTime", clock.now + 86400000)).toString();
        String catalog = encryptedFixture().toString();
        for (String response : Arrays.asList(login, account, catalog, rotated, account, catalog)) f.step(c -> c.bytes = response.getBytes(StandardCharsets.UTF_8));
        repository.login("onevpn", "fixture@example.invalid", "synthetic-password", List.of());
        clock.advance(900000); repository.refresh("onevpn", List.of());
        assertEquals(6, f.opened.size()); assertEquals(1, repository.nodes().size()); assertTrue(repository.status("onevpn").getBoolean("connected"));
        JSONObject posted = new JSONObject(f.opened.get(0).posted.toString("UTF-8"));
        assertEquals(3, posted.length()); assertEquals("android_app", posted.getString("appId"));
        assertEquals("fixture@example.invalid", posted.getString("email")); assertEquals("synthetic-password", posted.getString("password"));
        assertEquals("{\"refreshToken\":\"first-refresh\"}", f.opened.get(3).posted.toString("UTF-8"));
        for (int i = 0; i < f.opened.size(); i++) {
            Connection connection = f.opened.get(i); identityHeaders(connection);
            assertEquals(i == 0 || i == 3 ? "POST" : "GET", connection.getRequestMethod());
            assertEquals(i == 0 || i == 3 ? null : "Bearer " + (i < 3 ? "first-access" : "rotated-access"), connection.getRequestProperty("Authorization"));
        }
        assertEquals("rotated-refresh", store.saved.get("onevpn").getJSONObject("session").getString("refreshToken"));
    }
    @Test public void octohideV1AndInvalidRequestsDoNotReadOrReceiveOneVpnIdentity() throws Exception {
        AtomicInteger reads = new AtomicInteger();
        Fixture f = new Fixture(new OneVpnIdentity(() -> { reads.incrementAndGet(); throw new AssertionError("Other providers must not collect OneVPN metadata"); }));
        f.http.octo(Map.of("action", "init"), "account"); f.http.v1Subscription(V1ProviderRepositoryTest.URL);
        assertEquals("Autopilot/Octohide", f.opened.get(0).getRequestProperty("User-Agent"));
        assertEquals("Autopilot/V1VPN", f.opened.get(1).getRequestProperty("User-Agent"));
        for (Connection connection : f.opened) for (String header : OneVpnIdentity.HEADER_NAMES)
            if (!header.equals("User-Agent")) assertNull(connection.getRequestProperty(header));
        failure("INVALID_INPUT", () -> f.http.one("/untrusted", null, null, "account"));
        failure("AUTH_REQUIRED", () -> f.http.one(PATH, null, "invalid token", "account"));
        assertEquals(0, reads.get()); assertEquals(0, f.opened.get(2).connects);
    }
    @Test public void identityFailureUsesWholeUnknownFallbackWithoutChangingAuthenticationOrRetry() throws Exception {
        AtomicInteger reads = new AtomicInteger();
        Fixture f = new Fixture(new OneVpnIdentity(() -> { reads.incrementAndGet(); throw new SecurityException("private metadata fixture"); }));
        f.get(); f.get(); assertEquals(1, reads.get()); assertEquals(2, f.opened.size());
        for (Connection connection : f.opened) {
            for (String header : OneVpnIdentity.HEADER_NAMES)
                assertEquals(header.equals("User-Agent") ? "OneVPN/unknown (unknown unknown)" : "unknown", connection.getRequestProperty(header));
            assertEquals("Bearer synthetic-access", connection.getRequestProperty("Authorization"));
        }
    }
    @Test public void cancellationAndDeadlineDuringFirstIdentityReadPreventLateConnections() throws Exception {
        AtomicReference<ProviderHttp> owner = new AtomicReference<>();
        Fixture cancelled = new Fixture(new OneVpnIdentity(() -> { owner.get().abort(); return new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"); }));
        owner.set(cancelled.http); failure("ABORTED", cancelled::get);
        assertEquals(1, cancelled.opened.size()); assertEquals(0, cancelled.opened.get(0).connects);
        cancelled.get(); assertEquals(1, cancelled.opened.get(1).connects);
        AtomicReference<Fixture> deadlineOwner = new AtomicReference<>();
        Fixture timedOut = new Fixture(new OneVpnIdentity(() -> { deadlineOwner.get().time.addAndGet(TimeUnit.SECONDS.toNanos(21)); return new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"); }));
        deadlineOwner.set(timedOut); failure("TIMEOUT", timedOut::get);
        assertEquals(1, timedOut.opened.size()); assertEquals(0, timedOut.opened.get(0).connects);
    }
    @Test public void runtimeCatalogIsFixedHttpsAndImmutable() {
        assertEquals(Arrays.asList("https://api.101proxy.top", "https://api.101vi.com", "https://api.101p.win"), ProviderHttp.oneOrigins());
        assertEquals(Arrays.asList("primary", "mirror-vi", "mirror-p"), ProviderHttp.oneOriginIds());
        try { ProviderHttp.oneOrigins().set(0, "https://untrusted.invalid"); fail(); } catch (UnsupportedOperationException expected) { }
    }
    @Test public void onlyKnownEndpointPathsCanReachTransport() throws Exception {
        Fixture f = new Fixture();
        for (String path : Arrays.asList("https://other.invalid/api/auth/login", "/api/user/client-info?token=x", "/api/auth/logout", "//other.invalid/"))
            failure("INVALID_INPUT", () -> f.http.one(path, null, "synthetic-access", "account"));
        assertTrue(f.opened.isEmpty());
    }
    @Test public void failedDnsMovesGetToMirrorAndKeepsItForNextRequest() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.connectFailure = new UnknownHostException("private transport material"));
        assertTrue(f.get().getBoolean("fixture")); assertTrue(f.get().getBoolean("fixture"));
        assertEquals(Arrays.asList("api.101proxy.top", "api.101vi.com", "api.101vi.com"), Arrays.asList(f.urls.get(0).getHost(), f.urls.get(1).getHost(), f.urls.get(2).getHost()));
        assertEquals("mirror-vi", f.http.oneOriginId());
        for (Connection c : f.opened) { assertEquals("Bearer synthetic-access", c.getRequestProperty("Authorization")); assertEquals(1, c.disconnects); }
    }
    @Test public void allOriginsAreVisitedAtMostOnceAndErrorDiagnosticsUseFixedIds() throws Exception {
        Fixture f = new Fixture(); for (int i = 0; i < 3; i++) f.step(c -> c.connectFailure = new ConnectException("private material"));
        ProviderException error = failure("NETWORK_ERROR", f::get);
        assertEquals(3, f.opened.size()); assertEquals("mirror-p", error.origin); assertEquals(3, error.attempt);
        JSONObject diagnostic = error.diagnostic("onevpn", "refresh", 1700000000000L);
        assertEquals("mirror-p", diagnostic.getString("origin")); assertEquals(3, diagnostic.getInt("attempt"));
        assertFalse(diagnostic.toString().contains("private")); assertFalse(diagnostic.toString().contains("https://"));
    }
    @Test public void tlsFailureBeforeSendCanFailOverWithoutDisablingVerification() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.connectFailure = new SSLHandshakeException("synthetic invalid certificate"));
        f.get();
        for (Connection c : f.opened) {
            assertSame(HttpsURLConnection.getDefaultSSLSocketFactory(), c.getSSLSocketFactory());
            assertSame(HttpsURLConnection.getDefaultHostnameVerifier(), c.getHostnameVerifier());
            assertFalse(c.getInstanceFollowRedirects());
        }
        assertEquals(2, f.opened.size());
    }
    @Test public void unsentLoginMovesHostsAndRetainsExactJsonForm() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.connectFailure = new ConnectException("fixture refused before send"));
        JSONObject login = new JSONObject().put("email", "fixture@example.invalid").put("password", "synthetic-password").put("appId", "android_app");
        f.http.one("/api/auth/login", login, null, "login-request");
        assertEquals(2, f.opened.size()); assertEquals(0, f.opened.get(0).posted.size());
        assertEquals(login.toString(), f.opened.get(1).posted.toString("UTF-8"));
        assertEquals("POST", f.opened.get(1).getRequestMethod());
        assertEquals("application/json", f.opened.get(1).getRequestProperty("Content-Type"));
        assertNull(f.opened.get(1).getRequestProperty("Authorization"));
    }
    @Test public void ambiguousPostedLoginAndRotationAreNeverReplayed() throws Exception {
        for (String path : Arrays.asList("/api/auth/login", "/api/auth/refresh")) {
            Fixture f = new Fixture(); f.step(c -> c.responseFailure = new SocketException("response lost after processing"));
            failure("NETWORK_ERROR", () -> f.http.one(path, new JSONObject().put("refreshToken", "synthetic"), null, "session-refresh"));
            assertEquals(1, f.opened.size()); assertTrue(f.opened.get(0).posted.size() > 0);
        }
    }
    @Test public void receiveTimeoutDoesNotReplayEvenReadOnlyGet() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.responseFailure = new SocketTimeoutException("receive timeout"));
        failure("TIMEOUT", f::get); assertEquals(1, f.opened.size());
    }
    @Test public void connectTimeoutCanFailOverWithinTheSharedBudget() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.connectFailure = new SocketTimeoutException("connect timeout"));
        f.get(); assertEquals(2, f.opened.size());
        for (Connection c : f.opened) assertTrue(c.getConnectTimeout() <= 5000);
    }
    @Test public void actualHttpRefusalsRedirectsAndGatewayErrorsNeverMoveHosts() throws Exception {
        for (int status : new int[]{301, 302, 400, 401, 403, 404, 408, 429, 500, 502, 503, 504}) {
            Fixture f = new Fixture(); f.step(c -> c.status = status);
            try { f.get(); fail(); } catch (ProviderException error) { assertEquals(status, error.httpStatus); }
            assertEquals(1, f.opened.size()); assertFalse(f.opened.get(0).getInstanceFollowRedirects());
        }
    }
    @Test public void responseBodyFailureCannotTriggerCrossHostReplay() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.bodyFailure = new SocketException("body lost after HTTP200"));
        failure("NETWORK_ERROR", f::get); assertEquals(1, f.opened.size());
    }
    @Test public void malformedJsonAndUtf8AreTerminalContractErrors() throws Exception {
        for (byte[] bytes : new byte[][]{"not-json".getBytes(StandardCharsets.UTF_8), {(byte) 0xc3, 0x28}}) {
            Fixture f = new Fixture(); f.step(c -> c.bytes = bytes);
            failure("INVALID_RESPONSE", f::get); assertEquals(1, f.opened.size());
        }
    }
    @Test public void connectionTimeSpentOnFirstHostReducesTheNextHostsBudget() throws Exception {
        Fixture f = new Fixture(); f.step(c -> { f.time.addAndGet(TimeUnit.SECONDS.toNanos(19)); c.connectFailure = new UnknownHostException(); });
        f.get(); assertEquals(2, f.opened.size());
        assertTrue(f.opened.get(1).getConnectTimeout() <= 1000); assertTrue(f.opened.get(1).getReadTimeout() <= 1000);
    }
    @Test public void exhaustedBudgetCannotStartTheNextHost() throws Exception {
        Fixture f = new Fixture(); f.step(c -> { f.time.addAndGet(TimeUnit.SECONDS.toNanos(21)); c.connectFailure = new UnknownHostException(); });
        failure("TIMEOUT", f::get); assertEquals(1, f.opened.size());
    }
    @Test public void realDeadlineDisconnectsTheSinglePendingAttempt() throws Exception {
        Fixture f = new Fixture(70); f.step(c -> { c.entered = new CountDownLatch(1); c.released = new CountDownLatch(1); c.responseFailure = new SocketException("disconnected"); });
        long started = System.nanoTime(); failure("TIMEOUT", f::get);
        assertTrue(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) < 1000); assertEquals(1, f.opened.size());
    }
    @Test public void abortDisconnectsWithoutFailoverAndLaterExplicitRequestsStillWork() throws Exception {
        Fixture f = new Fixture(); CountDownLatch entered = new CountDownLatch(1);
        f.step(c -> { c.entered = entered; c.released = new CountDownLatch(1); c.responseFailure = new SocketException("cancelled"); });
        ExecutorService worker = Executors.newSingleThreadExecutor();
        try {
            Future<String> outcome = worker.submit(() -> { try { f.get(); return "unexpected success"; } catch (ProviderException error) { return error.code; } });
            assertTrue(entered.await(1, TimeUnit.SECONDS)); f.http.abort();
            assertEquals("ABORTED", outcome.get(1, TimeUnit.SECONDS)); assertEquals(1, f.opened.size());
            assertTrue(f.get().getBoolean("fixture")); assertEquals(2, f.opened.size());
        } finally { worker.shutdownNow(); }
    }
    @Test public void interruptedCallerCannotOpenAnyHost() throws Exception {
        Fixture f = new Fixture(); Thread.currentThread().interrupt();
        try { failure("ABORTED", f::get); assertTrue(f.opened.isEmpty()); }
        finally { Thread.interrupted(); }
    }
    @Test public void octohideKeepsItsOwnSingleOriginAndNeverUsesOneVpnFailover() throws Exception {
        Fixture f = new Fixture(); f.step(c -> c.connectFailure = new ConnectException("fixture"));
        failure("NETWORK_ERROR", () -> f.http.octo(Map.of("action", "init"), "account"));
        assertEquals(1, f.opened.size()); assertEquals(ProviderHttp.OCTO_URL, f.urls.get(0).toString());
    }
    @Test public void malformedAuthorizationIsRejectedBeforeConnectingWithoutFailover() throws Exception {
        for (String token : Arrays.asList("", "bad token", "first\nsecond\nthird", "bad\r\nheader\r\nvalue", "bad\u007ftoken")) {
            Fixture f = new Fixture();
            failure("AUTH_REQUIRED", () -> f.http.one(PATH, null, token, "account"));
            assertEquals(1, f.opened.size()); assertEquals(0, f.opened.get(0).connects);
        }
    }
    @Test public void diagnosticOriginCannotContainArbitraryTextOrCrossProviderMetadata() throws Exception {
        ProviderException invalid = new ProviderException("NETWORK_ERROR", "account").withOneTransport("https://private.invalid/token", 9);
        assertNull(invalid.origin); assertEquals(0, invalid.attempt);
        ProviderException known = invalid.withOneTransport("mirror-vi", 2);
        assertFalse(known.diagnostic("octohide", "refresh", 1700000000000L).has("origin"));
    }
}
