package app.autopilot.android;

import org.junit.Test;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import static org.junit.Assert.*;

/** Deterministic SDK-field fixtures only; no account, SDK plugin or network access. */
public final class OneVpnIdentityTest {
    static Map<String, String> expected() {
        return Map.of("X-App-Version", "1.5.4", "X-App-Build", "2026114701", "X-Platform", "Android",
                "X-OS-Version", "16", "X-Device-Model", "FixtureMaker Fixture Model",
                "User-Agent", "OneVPN/1.5.4 (Android 16)");
    }
    private static void unknown(Map<String, String> headers) {
        assertEquals(new HashSet<>(OneVpnIdentity.HEADER_NAMES), headers.keySet());
        for (String name : OneVpnIdentity.HEADER_NAMES) assertEquals(name, name.equals("User-Agent") ? "OneVPN/unknown (unknown unknown)" : "unknown", headers.get(name));
    }
    @Test public void profilePinsSuppliedApkAndExactHeaderShapeWithoutHostAppMetadata() {
        OneVpnIdentity identity = new OneVpnIdentity(() -> new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"));
        assertEquals(expected(), identity.headers()); assertEquals("android_app", OneVpnIdentity.LOGIN_APP_ID);
        assertEquals("top.proxy101.onevpn", OneVpnIdentity.PACKAGE_NAME);
        assertEquals("d1bc9932f9c89c0608406ed8774c1b42d2461fad2e78f77c48624a3d24dbbe2e", OneVpnIdentity.APK_SHA256);
        assertEquals("01e192f7a0d4156e847e62b49d10587f9a8ddbba797a0aeea76c6f9d5219a991", OneVpnIdentity.LIBAPP_SHA256);
        assertEquals("ff60911a10d881d7211bb7e6135159c6ddc90d18e6c177eea60bb3fe797b2888", OneVpnIdentity.LIBFLUTTER_SHA256);
        assertFalse(identity.headers().get("User-Agent").contains("Fixture")); assertFalse(identity.headers().get("User-Agent").contains("2026114701"));
        try { identity.headers().put("X-Device-Model", "changed"); fail(); } catch (UnsupportedOperationException expected) { }
        try { OneVpnIdentity.HEADER_NAMES.set(0, "changed"); fail(); } catch (UnsupportedOperationException expected) { }
    }
    @Test public void metadataIsLazyAndSuccessfulSnapshotIsCachedWithoutRecollection() {
        AtomicInteger reads = new AtomicInteger();
        AtomicReference<OneVpnIdentity.DeviceFields> fields = new AtomicReference<>(new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"));
        OneVpnIdentity identity = new OneVpnIdentity(() -> { reads.incrementAndGet(); return fields.get(); });
        assertEquals(0, reads.get()); Map<String, String> first = identity.headers();
        fields.set(new OneVpnIdentity.DeviceFields("99", "other", "other"));
        assertSame(first, identity.headers()); assertEquals(expected(), first); assertEquals(1, reads.get());
    }
    @Test public void initializationFailureCachesTheWholeOfficialUnknownShapeAndDoesNotLeakErrors() {
        AtomicInteger reads = new AtomicInteger();
        OneVpnIdentity identity = new OneVpnIdentity(() -> { reads.incrementAndGet(); throw new SecurityException("private fixture metadata"); });
        Map<String, String> first = identity.headers(); unknown(first);
        assertSame(first, identity.headers()); assertEquals(1, reads.get()); assertFalse(first.toString().contains("private"));
    }
    @Test public void unsafeOrMissingComponentsFailTheWholeSnapshotBeforeAnyHeaderCanBeInjected() {
        for (String invalid : Arrays.asList(null, "", "line\r\nInjected: secret", "tab\tvalue", "bad\u007fvalue", "\u4e2d\u6587", "a".repeat(OneVpnIdentity.MAX_COMPONENT_LENGTH + 1))) {
            for (int field = 0; field < 3; field++) {
                final int current = field;
                OneVpnIdentity identity = new OneVpnIdentity(() -> new OneVpnIdentity.DeviceFields(current == 0 ? invalid : "16", current == 1 ? invalid : "Maker", current == 2 ? invalid : "Model"));
                unknown(identity.headers());
                for (String value : identity.headers().values()) assertTrue(value.chars().allMatch(ch -> ch >= 0x20 && ch <= 0x7e));
            }
        }
        unknown(new OneVpnIdentity(() -> null).headers());
    }
    @Test public void supportedAsciiIsPreservedWithoutInventingCasingOrDeviceIdentifiers() {
        Map<String, String> headers = new OneVpnIdentity(() -> new OneVpnIdentity.DeviceFields("15.0-rc1", "fixture-maker", "Model_123 / Tablet")).headers();
        assertEquals("fixture-maker Model_123 / Tablet", headers.get("X-Device-Model"));
        assertEquals("OneVPN/1.5.4 (Android 15.0-rc1)", headers.get("User-Agent"));
        assertEquals(new HashSet<>(OneVpnIdentity.HEADER_NAMES), headers.keySet());
    }
    @Test public void concurrentFirstReadersShareOneCompleteImmutableSnapshot() throws Exception {
        AtomicInteger reads = new AtomicInteger(); CountDownLatch entered = new CountDownLatch(1), release = new CountDownLatch(1);
        OneVpnIdentity identity = new OneVpnIdentity(() -> { reads.incrementAndGet(); entered.countDown(); if (!release.await(2, TimeUnit.SECONDS)) throw new IllegalStateException(); return new OneVpnIdentity.DeviceFields("16", "FixtureMaker", "Fixture Model"); });
        ExecutorService workers = Executors.newFixedThreadPool(2);
        try {
            Future<Map<String, String>> first = workers.submit(identity::headers); assertTrue(entered.await(1, TimeUnit.SECONDS));
            Future<Map<String, String>> second = workers.submit(identity::headers); release.countDown();
            Map<String, String> result = first.get(1, TimeUnit.SECONDS); assertSame(result, second.get(1, TimeUnit.SECONDS));
            assertEquals(expected(), result); assertEquals(1, reads.get());
        } finally { release.countDown(); workers.shutdownNow(); assertTrue(workers.awaitTermination(2, TimeUnit.SECONDS)); }
    }
    @Test public void interruptedInitializationPreservesCancellationAndCachesFailure() {
        OneVpnIdentity identity = new OneVpnIdentity(() -> { throw new InterruptedException("synthetic cancellation"); });
        try { unknown(identity.headers()); assertTrue(Thread.currentThread().isInterrupted()); }
        finally { Thread.interrupted(); }
        unknown(identity.headers()); assertFalse(Thread.currentThread().isInterrupted());
    }
}
