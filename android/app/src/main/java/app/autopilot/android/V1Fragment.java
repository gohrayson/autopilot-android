package app.autopilot.android;

import org.json.JSONArray;
import org.json.JSONObject;
import java.util.Iterator;
import java.util.Set;

/** Converts the measured Hiddify TCP mask to the shared patched-core contract.
 * See native/README.md for the pinned source semantics. This never rewrites TLS
 * records or disables certificate verification. Unknown masks fail closed.
 */
final class V1Fragment {
    private V1Fragment() { }

    static JSONObject parse(String text) throws Exception {
        if (text == null || text.length() > 8192) throw new IllegalArgumentException();
        JSONObject root = new JSONObject(text);
        keys(root, Set.of("tcp"));
        JSONArray tcp = root.getJSONArray("tcp");
        if (tcp.length() != 1) throw new IllegalArgumentException();
        JSONObject mask = tcp.getJSONObject(0);
        keys(mask, Set.of("type", "settings"));
        Object type = mask.get("type");
        if (!(type instanceof String) || !"fragment".equalsIgnoreCase((String) type)) throw new IllegalArgumentException();
        JSONObject settings = mask.getJSONObject("settings");
        keys(settings, Set.of("packets", "length", "lengths", "delay", "delays", "maxSplit"));
        Object packets = settings.get("packets");
        if (!(packets instanceof String) || ((String) packets).isEmpty()) throw new IllegalArgumentException();
        JSONArray packetRange = range(packets, 1, 64, false);
        JSONArray lengths = ranges(settings, "lengths", "length", 1, 65535);
        JSONArray delays = ranges(settings, "delays", "delay", 0, 1000);
        return new JSONObject().put("packets", packetRange).put("lengths", lengths)
                .put("delays", delays).put("max-split", range(settings.has("maxSplit") ? settings.get("maxSplit") : 0, 0, 4096, true));
    }

    private static void keys(JSONObject object, Set<String> allowed) {
        Iterator<String> keys = object.keys();
        while (keys.hasNext()) if (!allowed.contains(keys.next())) throw new IllegalArgumentException();
    }

    private static JSONArray ranges(JSONObject settings, String plural, String singular, int min, int max) throws Exception {
        // Go unmarshals both fields before applying precedence. A malformed
        // singular field cannot hide behind a valid plural override.
        if (settings.has(singular)) range(settings.get(singular), 0, max, true);
        Object value = settings.has(plural) ? settings.get(plural) : null;
        // Hiddify uses the singular value when the plural list is absent/empty.
        if (value == null || value == JSONObject.NULL || value instanceof JSONArray && ((JSONArray) value).length() == 0) {
            value = settings.has(singular) ? settings.get(singular) : 0;
        }
        JSONArray result = new JSONArray();
        if (value instanceof JSONArray) {
            JSONArray values = (JSONArray) value;
            if (values.length() < 1 || values.length() > 64) throw new IllegalArgumentException();
            for (int i = 0; i < values.length(); i++) result.put(range(values.get(i), min, max, true));
        } else result.put(range(value, min, max, true));
        return result;
    }

    private static JSONArray range(Object value, int min, int max, boolean reorder) throws Exception {
        long left, right;
        if (value == JSONObject.NULL || value == null) value = 0;
        if (value instanceof String) {
            String raw = (String) value;
            if (raw.isEmpty()) raw = "0";
            if (!raw.matches("[0-9]{1,10}(?:-[0-9]{1,10})?")) throw new IllegalArgumentException();
            String[] pair = raw.split("-", -1);
            left = Long.parseLong(pair[0]); right = pair.length == 1 ? left : Long.parseLong(pair[1]);
        } else if (value instanceof Integer || value instanceof Long) {
            left = ((Number) value).longValue(); right = left;
        } else throw new IllegalArgumentException();
        if (reorder && left > right) { long swap = left; left = right; right = swap; }
        if (left < min || right > max || left > right) throw new IllegalArgumentException();
        return new JSONArray().put((int) left).put((int) right);
    }
}
