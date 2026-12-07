package app.autopilot.android;

import android.content.Context;
import android.os.Build;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import io.github.oviron.libmihomo.Clash;
import io.github.oviron.libmihomo.InvokeInterface;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.File;
import java.io.FileOutputStream;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import static org.junit.Assert.*;

/** Synthetic URI -> production profile -> actual JNI parser. No provider requests. */
@RunWith(AndroidJUnit4.class)
public final class V1SubscriptionNativeRuntimeTest {
    @Test(timeout = 90000) public void productionV1ProfilePreservesNativeFragmentation() throws Exception {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext();
        assertNull("Never replace an active user engine", ((AutopilotApp) context.getApplicationContext()).engine);
        File home = new File(context.getFilesDir(), "v1-native-probe-" + Long.toUnsignedString(System.nanoTime()));
        assertTrue(home.mkdir()); boolean loaded = false;
        try {
            String fm = "{\"tcp\":[{\"type\":\"fragment\",\"settings\":{\"packets\":\"1-3\",\"length\":\"100-200\",\"lengths\":[\"100-200\"],\"delays\":[],\"maxSplit\":\"\"}}]}";
            String uri = "vless://12345678-1234-4234-9234-123456789abc@127.0.0.1:443?security=tls&type=ws&sni=fixture.invalid&host=fixture.invalid&path=%2Fws&fp=firefox&fm="
                    + URLEncoder.encode(fm, StandardCharsets.UTF_8) + "#Japan-WS-Fixture";
            Node node = V1Subscription.parse(uri).nodes.get(0);
            JSONObject profile = VpnEngine.configuration(List.of(node), new HashMap<>());
            assertFalse(profile.getJSONObject("tun").getBoolean("enable"));
            JSONObject outbound = profile.getJSONArray("proxies").getJSONObject(0);
            assertEquals("[1,3]", outbound.getJSONObject("tcp-fragment-opts").getJSONArray("packets").toString());
            assertFalse(outbound.optBoolean("skip-cert-verify"));
            write(home, profile);
            Clash.INSTANCE.load(context.getApplicationInfo().nativeLibraryDir);
            Clash.INSTANCE.assertReady(); loaded = true;
            assertEquals("Actual patched JNI must accept the production V1 profile", "", setup(home, node.name));
            // The old core silently ignores this field. Rejecting invalid native
            // settings proves the shipped AAR contains the custom implementation.
            outbound.getJSONObject("tcp-fragment-opts").put("packets", new org.json.JSONArray().put(1).put(65));
            write(home, profile);
            String rejected = setup(home, node.name);
            assertNotNull(rejected);
            assertFalse("Core ignored invalid fragmentation settings", rejected.isEmpty());
            assertTrue("Expected fragmentation-specific native validation", rejected.toLowerCase(java.util.Locale.ROOT).contains("fragment"));
            System.out.println("V1_NATIVE_FRAGMENT_RECEIPT uriToProfile=true nativeAccepted=true invalidOptionRejected=true tlsVerification=true ABI=" + Build.SUPPORTED_ABIS[0]);
        } finally {
            if (loaded) Clash.INSTANCE.stopTun();
            assertEquals(context.getFilesDir().getCanonicalFile(), home.getCanonicalFile().getParentFile());
            File[] files = home.listFiles(); if (files != null) for (File file : files) if (file.isFile()) file.delete();
            home.delete();
        }
    }
    private static void write(File home, JSONObject profile) throws Exception {
        try (FileOutputStream out = new FileOutputStream(new File(home, "config.yaml"))) {
            out.write(CoreConfigEncoding.encode(profile)); out.getFD().sync();
        }
    }
    private static String setup(File home, String selected) throws Exception {
        JSONObject init = new JSONObject().put("home-dir", home.getAbsolutePath()).put("version", Build.VERSION.SDK_INT);
        JSONObject settings = new JSONObject().put("selected-map", new JSONObject().put("AUTOPILOT", selected));
        CompletableFuture<String> result = new CompletableFuture<>();
        Clash.INSTANCE.quickSetup(init.toString(), settings.toString(), (InvokeInterface) result::complete);
        return result.get(35, TimeUnit.SECONDS);
    }
}
