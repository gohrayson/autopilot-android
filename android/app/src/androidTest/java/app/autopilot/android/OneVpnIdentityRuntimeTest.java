package app.autopilot.android;

import android.os.Build;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import javax.crypto.Cipher;
import javax.crypto.spec.IvParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import javax.net.ssl.HttpsURLConnection;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.cert.Certificate;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;
import static org.junit.Assert.*;

/** Real Android SDK metadata and production provider pipeline; HTTPS fixtures never open sockets. */
@RunWith(AndroidJUnit4.class)
public final class OneVpnIdentityRuntimeTest {
    private static final class Store extends SecureStore {
        final Map<String, String> saved = new HashMap<>();
        Store() { super(); }
        @Override public JSONObject load(String name) throws ProviderException {
            try { return saved.containsKey(name) ? new JSONObject(saved.get(name)) : null; }
            catch (Exception error) { throw new ProviderException("CREDENTIAL_STORE", "restore"); }
        }
        @Override public void save(String name, JSONObject value) { if (value == null) saved.remove(name); else saved.put(name, value.toString()); }
    }
    private static final class CapturedHttps extends HttpsURLConnection {
        final Map<String, String> headers = new LinkedHashMap<>();
        final ByteArrayOutputStream posted = new ByteArrayOutputStream(); final byte[] response;
        int connects, disconnects;
        CapturedHttps(URL url, String response) { super(url); this.response = response.getBytes(StandardCharsets.UTF_8); }
        @Override public void setRequestProperty(String name, String value) { super.setRequestProperty(name, value); headers.put(name, value); }
        @Override public void connect() { connects++; } // Owned in-memory fixture: never url.openConnection() or DNS.
        @Override public int getResponseCode() { return 200; }
        @Override public OutputStream getOutputStream() { return posted; }
        @Override public InputStream getInputStream() { return new ByteArrayInputStream(response); }
        @Override public long getContentLengthLong() { return response.length; }
        @Override public String getHeaderField(String name) { return null; }
        @Override public void disconnect() { disconnects++; }
        @Override public boolean usingProxy() { return false; }
        @Override public String getCipherSuite() { return "owned-in-memory-fixture"; }
        @Override public Certificate[] getLocalCertificates() { return null; }
        @Override public Certificate[] getServerCertificates() { return null; }
    }
    private static String encryptedCatalog() throws Exception {
        byte[] iv = new byte[16]; Cipher cipher = Cipher.getInstance("AES/CBC/PKCS5Padding");
        cipher.init(Cipher.ENCRYPT_MODE, new SecretKeySpec("x9Kp2mNv7QwTr4Yb8FjHs6DcAeLg0UiZ".getBytes(StandardCharsets.UTF_8), "AES"), new IvParameterSpec(iv));
        String yaml = "proxies:\n  - name: Japan identity fixture\n    type: vless\n    server: fixture.invalid\n    port: 443\n    uuid: 12345678-1234-4234-9234-123456789abc\n";
        return new JSONObject().put("iv", Base64.getEncoder().encodeToString(iv)).put("data", Base64.getEncoder().encodeToString(cipher.doFinal(yaml.getBytes(StandardCharsets.UTF_8)))).toString();
    }
    @Test(timeout=60000) public void actualAndroidBuildFieldsReachOnlyOwnedOneVpnLoginRefreshAndGetFixtures() throws Exception {
        assertNotNull(Build.VERSION.RELEASE); assertNotNull(Build.MANUFACTURER); assertNotNull(Build.MODEL);
        Map<String, String> expected = Map.of("X-App-Version", "1.5.4", "X-App-Build", "2026114701", "X-Platform", "Android",
                "X-OS-Version", Build.VERSION.RELEASE, "X-Device-Model", Build.MANUFACTURER + " " + Build.MODEL,
                "User-Agent", "OneVPN/1.5.4 (Android " + Build.VERSION.RELEASE + ")");
        OneVpnIdentity identity = new OneVpnIdentity(); assertEquals(expected, identity.headers());
        AtomicLong now = new AtomicLong(1700000000000L); String catalog = encryptedCatalog();
        List<CapturedHttps> captured = new ArrayList<>(); Store store = new Store();
        ProviderHttp http = new ProviderHttp(url -> {
            assertTrue(ProviderHttp.oneOrigins().stream().anyMatch(origin -> url.toString().startsWith(origin + "/"))
                    || url.toString().equals(ProviderHttp.OCTO_URL) || url.getHost().equals("www.softvtun.pro"));
            String body;
            if (url.getPath().equals("/api/auth/login")) body = "{\"accessToken\":\"first-access\",\"refreshToken\":\"first-refresh\",\"deviceId\":\"fixture-device\",\"expiresIn\":900}";
            else if (url.getPath().equals("/api/auth/refresh")) body = "{\"accessToken\":\"rotated-access\",\"refreshToken\":\"rotated-refresh\",\"deviceId\":\"fixture-device\",\"expiresIn\":900}";
            else if (url.getPath().equals("/api/user/client-info")) body = "{\"status\":\"success\",\"user\":{\"email\":\"fixture@example.invalid\",\"isBanned\":false,\"expireTime\":1700086400000}}";
            else if (url.getPath().equals("/api/user/subscription/encrypted")) body = catalog;
            else body = "{\"fixture\":true}";
            CapturedHttps connection = new CapturedHttps(url, body); captured.add(connection); return connection;
        }, System::nanoTime, 20000, identity);
        ProviderRepository repository = new ProviderRepository(store, http, now::get, now::addAndGet);
        repository.login("onevpn", "fixture@example.invalid", "synthetic-password", List.of());
        now.addAndGet(900000); repository.refresh("onevpn", List.of());
        assertTrue(repository.status("onevpn").getBoolean("connected")); assertEquals(1, repository.nodes().size()); assertEquals(6, captured.size());
        JSONObject login = new JSONObject(captured.get(0).posted.toString("UTF-8"));
        assertEquals(3, login.length()); assertEquals("android_app", login.getString("appId"));
        assertEquals("fixture@example.invalid", login.getString("email")); assertEquals("synthetic-password", login.getString("password"));
        assertEquals("{\"refreshToken\":\"first-refresh\"}", captured.get(3).posted.toString("UTF-8"));
        for (int i = 0; i < captured.size(); i++) {
            CapturedHttps connection = captured.get(i);
            for (Map.Entry<String, String> header : expected.entrySet()) assertEquals(header.getKey(), header.getValue(), connection.headers.get(header.getKey()));
            assertEquals("application/json", connection.headers.get("Accept")); assertFalse(connection.getInstanceFollowRedirects());
            assertSame(HttpsURLConnection.getDefaultHostnameVerifier(), connection.getHostnameVerifier()); assertSame(HttpsURLConnection.getDefaultSSLSocketFactory(), connection.getSSLSocketFactory());
            assertEquals(i == 0 || i == 3 ? "POST" : "GET", connection.getRequestMethod());
            assertEquals(i == 0 || i == 3 ? null : "Bearer " + (i < 3 ? "first-access" : "rotated-access"), connection.headers.get("Authorization"));
            assertEquals(1, connection.connects); assertTrue(connection.disconnects > 0);
        }
        http.octo(Map.of("action", "init"), "account");
        http.v1Subscription("https://www.softvtun.pro/api/subscription?user=0123456789abcdef01234567");
        for (int i = 6; i < captured.size(); i++) for (String name : expected.keySet()) if (!name.equals("User-Agent")) assertNull(captured.get(i).headers.get(name));
        assertEquals("Autopilot/Octohide", captured.get(6).headers.get("User-Agent")); assertEquals("Autopilot/V1VPN", captured.get(7).headers.get("User-Agent"));
        assertSame(identity.headers(), identity.headers());
        assertFalse(repository.status("onevpn").toString().contains("synthetic-password"));
        System.out.println("ONEVPN_ANDROID_IDENTITY_RUNTIME_PASS actualSdkFields=true loginAndroidAppId=true authAndRotation=true providerIsolation=true noExternalSockets=true noProviderRequests=true");
    }
}
