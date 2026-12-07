package app.autopilot.android;

import org.json.JSONArray;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.net.IDN;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** V1VPN's observed HTTPS subscription contract. All diagnostics are aggregate, never URI data. */
public final class V1Subscription {
    private static final int MAX_TEXT = 8 * 1024 * 1024, MAX_LINES = 2000, MAX_LINE = 16384;
    public static final Set<String> HOSTS = Collections.unmodifiableSet(new HashSet<>(java.util.Arrays.asList(
            "softvtun.pro", "www.softvtun.pro", "vsoftun.com", "www.vsoftun.com")));
    public static final Set<String> SKIP_REASONS = Set.of("unsupported-fragmentation", "unsupported", "malformed", "duplicate", "junk", "reserved-name", "missing-name", "missing-type", "missing-server", "bad-port", "not-an-object");
    private V1Subscription() { }

    public static String validateUrl(String value) throws ProviderException {
        try {
            if (value == null || value.length() > 2048 || !value.equals(value.trim())) throw new Exception();
            URI uri = new URI(value);
            String host = uri.getHost() == null ? "" : uri.getHost().toLowerCase(Locale.ROOT);
            if (!"https".equals(uri.getScheme()) || !HOSTS.contains(host) || uri.getRawUserInfo() != null ||
                    (uri.getPort() != -1 && uri.getPort() != 443) || uri.getRawFragment() != null ||
                    !"/api/subscription".equals(uri.getRawPath()) || uri.getRawQuery() == null ||
                    !uri.getRawQuery().matches("user=[a-fA-F0-9]{24}")) throw new Exception();
            return "https://" + host + "/api/subscription?" + uri.getRawQuery();
        } catch (Exception invalid) { throw new ProviderException("INVALID_SUBSCRIPTION_URL", "subscription-url"); }
    }

    public static final class Result {
        public final List<Node> nodes;
        public final int total, skipped;
        private final Map<String, Integer> reasons;
        Result(List<Node> nodes, int total, Map<String, Integer> reasons) {
            this.nodes = Collections.unmodifiableList(new ArrayList<>(nodes)); this.total = total;
            this.skipped = total - nodes.size(); this.reasons = Collections.unmodifiableMap(new LinkedHashMap<>(reasons));
        }
        public JSONObject diagnostic() {
            JSONObject counts = new JSONObject(); reasons.forEach((key, value) -> { try { counts.put(key, value); } catch (Exception ignored) { } });
            return ProviderRepository.object("format", "uri-list", "total", total, "accepted", nodes.size(), "skipped", skipped, "reasons", counts);
        }
    }
    private static final class Rejected extends Exception {
        final String code;
        Rejected(String code) { this.code = code; }
    }

    public static Result parse(String input) throws ProviderException {
        try {
            if (input == null || input.isEmpty() || input.length() > MAX_TEXT || input.indexOf('\0') >= 0) throw new Exception();
            String text = input.replaceFirst("^\\uFEFF", "").trim();
            // The official feed is Base64 of a newline-separated URI list. Accept raw lists too.
            if (!text.contains("://")) {
                String encoded = text.replaceAll("[\\r\\n\\t ]", "");
                if (encoded.isEmpty() || encoded.length() > MAX_TEXT || !encoded.matches("[A-Za-z0-9+/_=-]+")) throw new Exception();
                if (encoded.indexOf('=') >= 0 && !encoded.matches("[^=]+={1,2}")) throw new Exception();
                if (encoded.length() % 4 == 1) throw new Exception();
                byte[] decoded = (encoded.indexOf('-') >= 0 || encoded.indexOf('_') >= 0 ? Base64.getUrlDecoder() : Base64.getDecoder()).decode(encoded);
                if (decoded.length > MAX_TEXT) throw new Exception();
                text = ProviderHttp.utf8(decoded).replaceFirst("^\\uFEFF", "").trim();
            }
            String[] lines = text.split("\\r?\\n", -1);
            if (lines.length > MAX_LINES) throw new Exception();
            List<Node> nodes = new ArrayList<>(); Set<String> names = new HashSet<>(), ids = new HashSet<>();
            Map<String, Integer> reasons = new LinkedHashMap<>(); int total = 0;
            for (String raw : lines) {
                String line = raw.trim(); if (line.isEmpty()) continue;
                total++;
                try {
                    if (line.length() > MAX_LINE) throw new Rejected("malformed");
                    JSONObject config = uri(line);
                    String name = config.getString("name"), unique = name;
                    int suffix = 2;
                    while (!names.add(unique)) unique = name.substring(0, Math.min(name.length(), 235)) + " #" + suffix++;
                    config.put("name", unique);
                    Node node;
                    try { node = new Node(config, "v1vpn", null); }
                    catch (Exception invalid) { throw new Rejected("junk"); }
                    if (!ids.add(node.id)) throw new Rejected("duplicate");
                    nodes.add(node);
                } catch (Rejected rejected) { reasons.merge(rejected.code, 1, Integer::sum); }
                catch (Exception malformed) { reasons.merge("malformed", 1, Integer::sum); }
            }
            if (nodes.isEmpty()) throw new ProviderException("INVALID_SUBSCRIPTION", "subscription-parse");
            return new Result(nodes, total, reasons);
        } catch (ProviderException failure) { throw failure; }
        catch (Exception invalid) { throw new ProviderException("INVALID_SUBSCRIPTION", "subscription-parse"); }
    }

    private static JSONObject uri(String text) throws Exception {
        URI uri = new URI(text);
        String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
        if (!Set.of("vless", "hysteria2", "hy2").contains(scheme)) throw new Rejected("unsupported");
        if (uri.getRawUserInfo() == null || uri.getHost() == null || uri.getPort() < 1 || uri.getPort() > 65535 ||
                uri.getRawPath() != null && !uri.getRawPath().isEmpty() && !"/".equals(uri.getRawPath())) throw new Exception();
        String host = uri.getHost();
        if (host.startsWith("[") && host.endsWith("]")) host = host.substring(1, host.length() - 1);
        if (NodeParser.ipFamily(host) == 0) {
            host = IDN.toASCII(host).toLowerCase(Locale.ROOT);
            if (host.length() > 253) throw new Exception();
            for (String label : host.split("\\.", -1)) if (!label.matches("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")) throw new Exception();
        }
        String name = uri.getRawFragment() == null ? "V1VPN " + scheme : decode(uri.getRawFragment());
        if (NodeParser.strictText(name, 240) == null) throw new Exception();
        JSONObject config = ProviderRepository.object("name", "V1VPN | " + name, "type", scheme.equals("hy2") ? "hysteria2" : scheme,
                "server", host, "port", uri.getPort(), "udp", true);
        Map<String, String> query = query(uri.getRawQuery());
        for (String key : Set.of("insecure", "allowInsecure", "skip-cert-verify")) {
            if (query.containsKey(key) && !Set.of("0", "false").contains(query.get(key))) throw new Rejected("unsupported");
        }
        String sni = query.getOrDefault("sni", query.get("peer"));
        if (sni != null && sni.isEmpty()) sni = null; // Empty SNI requests the TLS endpoint default; verification stays enabled.
        if (sni != null) { if (NodeParser.strictText(sni, 253) == null) throw new Exception(); config.put("sni", sni); }
        if (query.containsKey("alpn")) {
            JSONArray alpn = new JSONArray();
            for (String item : query.get("alpn").split(",", -1)) { if (NodeParser.strictText(item, 32) == null) throw new Exception(); alpn.put(item); }
            if (alpn.length() > 16) throw new Exception(); config.put("alpn", alpn);
        }
        if (!scheme.equals("vless")) {
            // Hiddify ignores the feed fingerprint metadata for QUIC/Hysteria2. It is not a QUIC Firefox setting.
            allowed(query, Set.of("fp", "security", "sni", "peer", "alpn", "obfs", "obfs-password", "mport", "insecure", "allowInsecure", "skip-cert-verify"));
            if (query.containsKey("security") && !"tls".equals(query.get("security"))) throw new Rejected("unsupported");
            String password = decode(uri.getRawUserInfo());
            if (NodeParser.strictText(password, 4096) == null) throw new Exception(); config.put("password", password);
            if (query.containsKey("obfs")) {
                if (!"salamander".equals(query.get("obfs")) || NodeParser.strictText(query.get("obfs-password"), 4096) == null) throw new Rejected("unsupported");
                config.put("obfs", "salamander").put("obfs-password", query.get("obfs-password"));
            } else if (query.containsKey("obfs-password")) throw new Exception();
            if (query.containsKey("mport")) config.put("ports", portRanges(query.get("mport")));
            return config;
        }
        allowed(query, Set.of("encryption", "security", "type", "sni", "peer", "fp", "alpn", "host", "path", "pbk", "sid", "spx", "flow", "fm", "insecure", "allowInsecure", "skip-cert-verify"));
        String uuid = decode(uri.getRawUserInfo());
        if (!uuid.matches("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")) throw new Exception();
        if (!"none".equals(query.getOrDefault("encryption", "none"))) throw new Rejected("unsupported");
        String transport = query.getOrDefault("type", "tcp"), security = query.getOrDefault("security", "none");
        if (!Set.of("tcp", "ws").contains(transport)) throw new Rejected("unsupported");
        if (!Set.of("tls", "reality").contains(security)) throw new Rejected("unsupported");
        if (query.containsKey("fm")) {
            try { config.put("tcp-fragment-opts", V1Fragment.parse(query.get("fm"))); }
            catch (Exception invalid) { throw new Rejected("unsupported-fragmentation"); }
        }
        config.put("uuid", uuid).put("tls", true);
        if (sni != null) { config.remove("sni"); config.put("servername", sni); }
        if (query.containsKey("fp")) { if (NodeParser.strictText(query.get("fp"), 40) == null) throw new Exception(); config.put("client-fingerprint", query.get("fp")); }
        if (query.containsKey("flow")) {
            if (!"xtls-rprx-vision".equals(query.get("flow")) || !transport.equals("tcp")) throw new Rejected("unsupported");
            config.put("flow", query.get("flow"));
        }
        if (security.equals("reality")) {
            if (sni == null || !transport.equals("tcp") || !query.getOrDefault("pbk", "").matches("[A-Za-z0-9_-]{43}") ||
                    !query.getOrDefault("sid", "").matches("(?:[a-fA-F0-9]{2}){0,8}")) throw new Exception();
            config.put("reality-opts", ProviderRepository.object("public-key", query.get("pbk"), "short-id", query.getOrDefault("sid", "")));
            // Mihomo does not send an HTTP crawler request; the optional Xray spider path has no handshake effect.
            if (query.containsKey("spx") && !"/".equals(query.get("spx")) && !"".equals(query.get("spx"))) throw new Rejected("unsupported");
        } else if (query.containsKey("pbk") || query.containsKey("sid") || query.containsKey("spx")) throw new Exception();
        if (transport.equals("ws")) {
            String path = query.getOrDefault("path", "/");
            if (NodeParser.strictText(path, 4096) == null || !path.startsWith("/")) throw new Exception();
            JSONObject options = ProviderRepository.object("path", path);
            if (query.containsKey("host")) { if (NodeParser.strictText(query.get("host"), 253) == null) throw new Exception(); options.put("headers", ProviderRepository.object("Host", query.get("host"))); }
            config.put("network", "ws").put("ws-opts", options);
        } else if (query.containsKey("host") || query.containsKey("path")) throw new Rejected("unsupported");
        return config;
    }
    private static void allowed(Map<String, String> query, Set<String> allowed) throws Rejected {
        for (String key : query.keySet()) if (!allowed.contains(key)) throw new Rejected("unsupported");
    }
    private static String portRanges(String raw) throws Exception {
        if (raw == null || raw.length() > 1024) throw new Exception();
        List<String> result = new ArrayList<>();
        for (String piece : raw.split(",", -1)) {
            String[] ends = piece.split("-", -1); if (ends.length < 1 || ends.length > 2) throw new Exception();
            int start = port(ends[0]), end = ends.length == 2 ? port(ends[1]) : start;
            if (start > end) throw new Exception(); result.add(start == end ? String.valueOf(start) : start + "-" + end);
        }
        return String.join(",", result);
    }
    private static int port(String raw) throws Exception {
        if (!raw.matches("[0-9]{1,5}")) throw new Exception(); int port = Integer.parseInt(raw);
        if (port < 1 || port > 65535) throw new Exception(); return port;
    }
    private static Map<String, String> query(String raw) throws Exception {
        Map<String, String> result = new LinkedHashMap<>(); if (raw == null) return result;
        for (String pair : raw.split("&", -1)) {
            int equal = pair.indexOf('='); if (equal < 1) throw new Exception();
            String key = decode(pair.substring(0, equal)), value = decode(pair.substring(equal + 1));
            if (NodeParser.strictText(key, 64) == null || value.length() > MAX_LINE || result.put(key, value) != null) throw new Exception();
        }
        return result;
    }
    private static String decode(String raw) throws Exception {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (int index = 0; index < raw.length();) {
            char c = raw.charAt(index);
            if (c == '%') {
                if (index + 2 >= raw.length()) throw new Exception();
                int high = Character.digit(raw.charAt(index + 1), 16), low = Character.digit(raw.charAt(index + 2), 16);
                if (high < 0 || low < 0) throw new Exception(); out.write(high * 16 + low); index += 3;
            } else {
                int point = raw.codePointAt(index); byte[] bytes = new String(Character.toChars(point)).getBytes(StandardCharsets.UTF_8);
                out.write(bytes); index += Character.charCount(point);
            }
        }
        return ProviderHttp.utf8(out.toByteArray());
    }
}
