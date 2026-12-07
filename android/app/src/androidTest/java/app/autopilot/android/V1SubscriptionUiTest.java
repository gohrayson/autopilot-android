package app.autopilot.android;

import android.app.AlertDialog;
import android.app.Instrumentation;
import android.content.Context;
import android.content.Intent;
import android.text.InputType;
import android.text.method.PasswordTransformationMethod;
import android.view.View;
import android.view.ViewGroup;
import android.view.inspector.WindowInspector;
import android.widget.EditText;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.File;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.Assert.*;

/** Isolated account-free UI/storage probe. No provider requests or VPN changes. */
@RunWith(AndroidJUnit4.class)
public final class V1SubscriptionUiTest {
    @Test(timeout=60000) public void sharedProviderPasswordsAreMaskedAndCancelDoesNotSignIn() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation(); Context context = instrumentation.getTargetContext();
        AutopilotApp app = (AutopilotApp) context.getApplicationContext(); assertNull("Use isolated emulator", app.engine); assertTrue("Use account-free emulator", app.providers.nodes().isEmpty());
        boolean automatic = app.updates.automaticChecks(), wifi = app.updates.wifiDownloads(), install = app.updates.automaticInstalls(); MainActivity activity = null;
        try {
            app.updates.preferences(false, wifi, false);
            activity = (MainActivity) instrumentation.startActivitySync(new Intent(context, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); instrumentation.waitForIdleSync();
            MainActivity current = activity; Method open = MainActivity.class.getDeclaredMethod("loginDialog", String.class, String.class); open.setAccessible(true);
            for (String provider : List.of("onevpn", "octohide")) {
                String before = app.providers.status(provider).toString();
                instrumentation.runOnMainSync(() -> { try { open.invoke(current, provider, provider.equals("onevpn") ? "OneVPN" : "Octohide"); } catch (Exception error) { throw new AssertionError(error); } }); instrumentation.waitForIdleSync();
                AtomicReference<EditText> password = new AtomicReference<>(), email = new AtomicReference<>(); AtomicReference<View> window = new AtomicReference<>();
                instrumentation.runOnMainSync(() -> { for (View root : WindowInspector.getGlobalWindowViews()) for (EditText edit : edits(root)) {
                    if ("Password".contentEquals(edit.getHint())) { password.set(edit); window.set(root); }
                    if ("Email".contentEquals(edit.getHint())) email.set(edit);
                } });
                EditText secret = password.get(); assertNotNull("Shared provider password editor exists", secret); assertNotNull(email.get()); assertFalse(secret.isSaveEnabled());
                assertEquals(InputType.TYPE_TEXT_VARIATION_PASSWORD, secret.getInputType() & InputType.TYPE_MASK_VARIATION); assertTrue("Shared login must preserve password masking", secret.getTransformationMethod() instanceof PasswordTransformationMethod);
                instrumentation.runOnMainSync(() -> { email.get().setText("fixture@example.invalid"); secret.setText("synthetic-shared-password"); }); instrumentation.waitForIdleSync();
                assertFalse("Rendered password is masked", "synthetic-shared-password".contentEquals(secret.getTransformationMethod().getTransformation(secret.getText(), secret)));
                instrumentation.runOnMainSync(() -> window.get().findViewById(android.R.id.button2).performClick()); instrumentation.waitForIdleSync();
                assertEquals("Cancelled password is cleared", "", secret.getText().toString()); assertEquals(before, app.providers.status(provider).toString()); assertEquals("", app.providerBusy); assertTrue(app.providers.nodes().isEmpty()); assertNull(app.engine);
            }
            System.out.println("SHARED_PROVIDER_PASSWORD_UI_PASS providers=onevpn,octohide masked=true cancelCleared=true accountStateUnchanged=true noProviderRequests=true");
        } finally {
            if (activity != null) { MainActivity close = activity; instrumentation.runOnMainSync(close::finish); instrumentation.waitForIdleSync(); }
            app.updates.preferences(automatic, wifi, install);
        }
    }
    @Test(timeout=60000) public void subscriptionInputIsMaskedUnsavedAndClearedOnCancel() throws Exception {
        Instrumentation instrumentation = InstrumentationRegistry.getInstrumentation(); Context context = instrumentation.getTargetContext();
        AutopilotApp app = (AutopilotApp) context.getApplicationContext(); assertNull("Use isolated emulator", app.engine); assertTrue("Use account-free emulator", app.providers.nodes().isEmpty());
        boolean automatic = app.updates.automaticChecks(), wifi = app.updates.wifiDownloads(), install = app.updates.automaticInstalls(); MainActivity activity = null;
        try {
            app.updates.preferences(false, wifi, false);
            activity = (MainActivity) instrumentation.startActivitySync(new Intent(context, MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); instrumentation.waitForIdleSync();
            MainActivity current = activity; Method open = MainActivity.class.getDeclaredMethod("v1Dialog"); open.setAccessible(true);
            instrumentation.runOnMainSync(() -> { try { open.invoke(current); } catch (Exception error) { throw new AssertionError(error); } }); instrumentation.waitForIdleSync();
            AtomicReference<EditText> input = new AtomicReference<>(); AtomicReference<View> window = new AtomicReference<>();
            instrumentation.runOnMainSync(() -> { for (View root : WindowInspector.getGlobalWindowViews()) for (EditText edit : edits(root)) if ("V1VPN HTTPS subscription URL".contentEquals(edit.getHint())) { input.set(edit); window.set(root); } });
            EditText url = input.get(); assertNotNull("Subscription editor exists", url); assertFalse(url.isSaveEnabled()); assertFalse(url.isSaveFromParentEnabled()); assertEquals(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS, url.getImportantForAutofill());
            assertEquals(InputType.TYPE_TEXT_VARIATION_PASSWORD, url.getInputType() & InputType.TYPE_MASK_VARIATION); assertTrue(url.getTransformationMethod() instanceof PasswordTransformationMethod); assertEquals("", url.getText().toString());
            instrumentation.runOnMainSync(() -> { url.setText("https://www.softvtun.pro/api/subscription?user=0123456789abcdef01234567"); window.get().findViewById(android.R.id.button2).performClick(); }); instrumentation.waitForIdleSync();
            assertEquals("Cancelled secret is cleared", "", url.getText().toString()); assertFalse(app.providers.status("v1vpn").optBoolean("configured")); assertTrue(app.providers.nodes().isEmpty()); assertNull(app.engine);
            JSONObject status = new JSONObject().put("provider", "v1vpn").put("configured", true).put("connected", true).put("phase", "ready").put("nodeCount", 41).put("skippedCount", 70).put("skipReasons", new JSONObject().put("unsupported-fragmentation", 70));
            String summary = MainActivity.accountSummary(status, System.currentTimeMillis()); assertTrue(summary.contains("Subscription configured")); assertTrue(summary.contains("41 cached nodes")); assertTrue(summary.contains("70 have unsupported fragmentation settings")); assertFalse(summary.contains("Paid subscription")); assertFalse(summary.contains("ends"));
            System.out.println("V1VPN_SECURE_INPUT_UI_PASS masked=true savedState=false autofill=false cancelCleared=true skipsVisible=true noProviderRequests=true");
        } finally {
            if (activity != null) { MainActivity close = activity; instrumentation.runOnMainSync(close::finish); instrumentation.waitForIdleSync(); }
            app.updates.preferences(automatic, wifi, install);
        }
    }
    @Test public void subscriptionUrlAndNodesAreEncryptedWithDigitIdentifier() throws Exception {
        Context context = InstrumentationRegistry.getInstrumentation().getTargetContext(); SecureStore store = new SecureStore(context);
        String name = "v1fixture"; JSONObject data = new JSONObject().put("subscriptionUrl", "https://www.softvtun.pro/api/subscription?user=0123456789abcdef01234567").put("nodePassword", "synthetic-v1-password");
        try {
            store.save(name, data); assertEquals(data.toString(), store.load(name).toString());
            String ciphertext = new String(Files.readAllBytes(new File(context.getNoBackupFilesDir(), "accounts/" + name + ".enc").toPath()), StandardCharsets.ISO_8859_1);
            assertFalse(ciphertext.contains("0123456789abcdef01234567")); assertFalse(ciphertext.contains("synthetic-v1-password"));
        } finally { store.save(name, null); }
        assertNull(store.load(name)); System.out.println("V1VPN_KEYSTORE_ROUNDTRIP_PASS encrypted=true digitIdentifier=true removal=true");
    }
    private static List<EditText> edits(View view) { List<EditText> result = new ArrayList<>(); if (view instanceof EditText) result.add((EditText) view); if (view instanceof ViewGroup) { ViewGroup group = (ViewGroup) view; for (int i = 0; i < group.getChildCount(); i++) result.addAll(edits(group.getChildAt(i))); } return result; }
}
