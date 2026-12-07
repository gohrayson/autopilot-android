package app.autopilot.android;

import android.os.Build;
import java.util.Arrays;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** OneVPN Android compatibility profile recovered from the supplied APK, not this app's version. */
public final class OneVpnIdentity {
    public static final String VERSION = "1.5.4";
    public static final String BUILD = "2026114701";
    public static final String PLATFORM = "Android";
    public static final String LOGIN_APP_ID = "android_app";
    public static final String PACKAGE_NAME = "top.proxy101.onevpn";
    public static final String APK_SHA256 = "d1bc9932f9c89c0608406ed8774c1b42d2461fad2e78f77c48624a3d24dbbe2e";
    public static final String LIBAPP_SHA256 = "01e192f7a0d4156e847e62b49d10587f9a8ddbba797a0aeea76c6f9d5219a991";
    public static final String LIBFLUTTER_SHA256 = "ff60911a10d881d7211bb7e6135159c6ddc90d18e6c177eea60bb3fe797b2888";
    static final List<String> HEADER_NAMES = Collections.unmodifiableList(Arrays.asList(
            "X-App-Version", "X-App-Build", "X-Platform", "X-OS-Version", "X-Device-Model", "User-Agent"));
    static final int MAX_COMPONENT_LENGTH = 120;
    private static final Map<String, String> UNKNOWN = profile("unknown", "unknown", "unknown", "unknown", "unknown");

    interface DeviceSource { DeviceFields read() throws Exception; }
    static final class DeviceFields {
        final String release, manufacturer, model;
        DeviceFields(String release, String manufacturer, String model) {
            this.release = release; this.manufacturer = manufacturer; this.model = model;
        }
    }
    private final DeviceSource source;
    private volatile Map<String, String> cached;

    // Only these three SDK fields feed AppInfoInterceptor in the verified APK.
    // The constructor does not read them: Octohide/V1VPN never need this identity.
    public OneVpnIdentity() { this(() -> new DeviceFields(Build.VERSION.RELEASE, Build.MANUFACTURER, Build.MODEL)); }
    OneVpnIdentity(DeviceSource source) {
        if (source == null) throw new IllegalArgumentException();
        this.source = source;
    }

    /**
     * A completed success or whole-profile failure is cached, matching the official flag.
     * Rejecting empty, control, non-ASCII or overlong components as whole-profile
     * failure, and single-flight initialization, are Autopilot safety adaptations.
     * The SDK source is synchronous field access: no I/O, identifiers,
     * reflection, background jobs or platform-plugin enumeration are introduced.
     */
    public Map<String, String> headers() {
        Map<String, String> ready = cached;
        if (ready != null) return ready;
        synchronized (this) {
            if (cached == null) {
                try {
                    DeviceFields fields = source.read();
                    if (fields == null || !safe(fields.release) || !safe(fields.manufacturer) || !safe(fields.model))
                        throw new IllegalArgumentException();
                    cached = profile(VERSION, BUILD, PLATFORM, fields.release, fields.manufacturer + " " + fields.model);
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt(); cached = UNKNOWN;
                } catch (Exception | LinkageError unavailable) {
                    cached = UNKNOWN;
                }
            }
            return cached;
        }
    }
    private static boolean safe(String value) {
        if (value == null || value.isEmpty() || value.length() > MAX_COMPONENT_LENGTH) return false;
        for (int i = 0; i < value.length(); i++) if (value.charAt(i) < 0x20 || value.charAt(i) > 0x7e) return false;
        return true;
    }
    private static Map<String, String> profile(String version, String build, String platform, String release, String model) {
        Map<String, String> headers = new LinkedHashMap<>();
        headers.put(HEADER_NAMES.get(0), version); headers.put(HEADER_NAMES.get(1), build);
        headers.put(HEADER_NAMES.get(2), platform); headers.put(HEADER_NAMES.get(3), release);
        headers.put(HEADER_NAMES.get(4), model);
        headers.put(HEADER_NAMES.get(5), "OneVPN/" + version + " (" + platform + " " + release + ")");
        return Collections.unmodifiableMap(headers);
    }
}
