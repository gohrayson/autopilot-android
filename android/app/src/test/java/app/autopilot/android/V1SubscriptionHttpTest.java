package app.autopilot.android;

import org.json.JSONObject;
import org.junit.Test;
import javax.net.ssl.HttpsURLConnection;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.cert.Certificate;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

/** Production transport through owned HTTPS connections. Never contacts a provider. */
public final class V1SubscriptionHttpTest {
    private static final String URL = V1ProviderRepositoryTest.URL;
    private static class Connection extends HttpsURLConnection {
        int status = 200, disconnects; long length = -1;
        byte[] bytes = V1ProviderRepositoryTest.uri("Japan fixture").getBytes(StandardCharsets.UTF_8);
        IOException failure; CountDownLatch entered, released; InputStream body;
        final ByteArrayOutputStream posted = new ByteArrayOutputStream();
        Connection(java.net.URL url) { super(url); }
        @Override public void connect() throws IOException { if (failure != null) throw failure; }
        @Override public int getResponseCode() throws IOException {
            if (entered != null) { entered.countDown(); try { released.await(2, TimeUnit.SECONDS); } catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); throw new IOException(interrupted); } }
            return status;
        }
        @Override public OutputStream getOutputStream() { return posted; }
        @Override public InputStream getInputStream() { return body != null ? body : new ByteArrayInputStream(bytes); }
        @Override public long getContentLengthLong() { return length; }
        @Override public String getHeaderField(String key) { return key.equalsIgnoreCase("Retry-After") ? "120" : key.equalsIgnoreCase("Location") ? "https://untrusted.invalid/?secret=never-follow" : null; }
        @Override public void disconnect() { disconnects++; if (released != null) released.countDown(); }
        @Override public boolean usingProxy() { return false; }
        @Override public String getCipherSuite() { return "fixture"; }
        @Override public Certificate[] getLocalCertificates() { return null; }
        @Override public Certificate[] getServerCertificates() { return null; }
    }
    private static final class Fixture {
        final List<Connection> connections = new ArrayList<>(); final AtomicLong now = new AtomicLong();
        java.util.function.Consumer<Connection> setup = ignored -> { }; final ProviderHttp http;
        Fixture() { this(20000); }
        Fixture(long timeout) { http = new ProviderHttp(url -> { Connection connection = new Connection(url); connections.add(connection); setup.accept(connection); return connection; }, now::get, timeout); }
    }
    private interface Job { void run() throws Exception; }
    private static ProviderException rejected(String code, Job job) throws Exception { try { job.run(); fail("Expected " + code); return null; } catch (ProviderException error) { assertEquals(code, error.code); assertFalse(error.getMessage().contains("0123456789abcdef")); assertFalse(error.diagnostic("v1vpn", "refresh", 1).toString().contains("0123456789abcdef")); return error; } }
    @Test public void rawUtf8ResponseParsesThroughProductionPipelineAndNeverPostsSecrets() throws Exception {
        Fixture f = new Fixture(); assertEquals(1, V1Subscription.parse(f.http.v1Subscription(URL)).nodes.size()); Connection connection = f.connections.get(0);
        assertEquals("GET", connection.getRequestMethod()); assertEquals(0, connection.posted.size()); assertFalse(connection.getInstanceFollowRedirects()); assertNull(connection.getRequestProperty("Authorization")); assertTrue(connection.disconnects > 0);
    }
    @Test public void invalidUrlNeverOpensConnectionAndRedirectIsTerminal() throws Exception {
        Fixture f = new Fixture(); rejected("INVALID_SUBSCRIPTION_URL", () -> f.http.v1Subscription("https://evil.invalid/")); assertTrue(f.connections.isEmpty());
        f.setup = connection -> connection.status = 302; ProviderException failure = rejected("REDIRECT_REJECTED", () -> f.http.v1Subscription(URL)); assertEquals(302, failure.httpStatus); assertEquals(1, f.connections.size());
    }
    @Test public void httpFailuresAreTypedAndNeverExposeResponseOrLocation() throws Exception {
        for (int status : List.of(401, 403, 429, 500)) {
            Fixture f = new Fixture(); f.setup = connection -> { connection.status = status; connection.bytes = "raw-private-secret".getBytes(StandardCharsets.UTF_8); };
            ProviderException error = rejected(status == 401 ? "SUBSCRIPTION_UNAVAILABLE" : status == 403 ? "REQUEST_BLOCKED" : status == 429 ? "RATE_LIMITED" : "HTTP_ERROR", () -> f.http.v1Subscription(URL));
            assertEquals(status, error.httpStatus); assertFalse(error.toString().contains("raw-private-secret")); if (status == 429) assertTrue(error.retryAt > System.currentTimeMillis());
        }
    }
    @Test public void malformedUtf8AndDeclaredOrStreamingOversizeAreRejected() throws Exception {
        Fixture malformed = new Fixture(); malformed.setup = connection -> connection.bytes = new byte[] {(byte) 0xff}; rejected("INVALID_RESPONSE", () -> malformed.http.v1Subscription(URL));
        Fixture declared = new Fixture(); declared.setup = connection -> connection.length = ProviderHttp.MAX_SUBSCRIPTION_BYTES + 1; rejected("INVALID_RESPONSE", () -> declared.http.v1Subscription(URL));
        Fixture streamed = new Fixture(); streamed.setup = connection -> connection.body = new InputStream() { int remaining = ProviderHttp.MAX_SUBSCRIPTION_BYTES + 1; public int read() { return remaining-- > 0 ? 'a' : -1; } public int read(byte[] target, int off, int len) { if (remaining == 0) return -1; int count = Math.min(remaining, len); Arrays.fill(target, off, off + count, (byte) 'a'); remaining -= count; return count; } }; rejected("INVALID_RESPONSE", () -> streamed.http.v1Subscription(URL));
    }
    @Test public void deadlineCoversTheWholeReadAndCancellationDisconnectsActiveRequest() throws Exception {
        Fixture deadline = new Fixture(); deadline.setup = connection -> connection.body = new ByteArrayInputStream(new byte[] {'a'}) { @Override public synchronized int read(byte[] b, int off, int len) { int value = super.read(b, off, len); deadline.now.addAndGet(TimeUnit.SECONDS.toNanos(21)); return value; } }; rejected("TIMEOUT", () -> deadline.http.v1Subscription(URL));
        Fixture f = new Fixture(); CountDownLatch entered = new CountDownLatch(1), released = new CountDownLatch(1); f.setup = connection -> { connection.entered = entered; connection.released = released; };
        ExecutorService worker = Executors.newSingleThreadExecutor();
        try { Future<String> pending = worker.submit(() -> f.http.v1Subscription(URL)); assertTrue(entered.await(1, TimeUnit.SECONDS)); f.http.abort(); try { pending.get(1, TimeUnit.SECONDS); fail(); } catch (ExecutionException error) { assertEquals("ABORTED", ((ProviderException) error.getCause()).code); } assertTrue(f.connections.get(0).disconnects > 0); }
        finally { released.countDown(); worker.shutdownNow(); }
    }
    @Test public void wallClockDeadlineInterruptsBlockedNetworkAndOctohideKeepsItsFixedEndpoint() throws Exception {
        Fixture deadline = new Fixture(50); CountDownLatch entered = new CountDownLatch(1), released = new CountDownLatch(1); deadline.setup = connection -> { connection.entered = entered; connection.released = released; }; rejected("TIMEOUT", () -> deadline.http.v1Subscription(URL));
        Fixture octo = new Fixture(); octo.setup = connection -> connection.bytes = "{\"fixture\":true}".getBytes(StandardCharsets.UTF_8); JSONObject result = octo.http.octo(Map.of("action", "init"), "init"); assertTrue(result.getBoolean("fixture")); assertEquals(ProviderHttp.OCTO_URL, octo.connections.get(0).getURL().toString()); assertEquals("POST", octo.connections.get(0).getRequestMethod());
    }
}
