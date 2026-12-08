// Closed configuration compiler for the privileged capture core. Provider
// credentials/configurations never enter this compiler. The broker supplies
// already verified trusted context; it must never deserialize that context
// from an ordinary client request.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace Autopilot.Tun {
  public sealed class TrustedProfileContext {
    public byte[] ContractBytes;
    public byte[] ProductContractBytes;
    public string DeviceName;
    public int ControllerPort;
    public string ControllerSecret;
    public int BackendPort;
    public string BackendImagePath;
    public bool GeoAvailable;
  }

  public static class Profile {
    public const int MaximumProfileBytes = SafeJson.MaximumBytes;
    public const string BackendName = "AP-BACKEND";
    public const string BackendSocketName = "AP-BACKEND-SOCKET";
    public const string DohResolver = "https://1.1.1.1/dns-query#AP-BACKEND";
    static readonly Regex DomainLabel = new Regex("\\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\z", RegexOptions.CultureInvariant);
    static readonly Regex AppName = new Regex("\\A[^\\\\/:*?\"<>|,()\\x00-\\x1f]{1,124}\\.exe\\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    static readonly Regex Device = new Regex("\\A[A-Za-z0-9][A-Za-z0-9_. -]{0,63}\\z", RegexOptions.CultureInvariant);

    sealed class Contract {
      public string[] Fields;
      public HashSet<string> Modes;
      public int MaxApps;
      public int MaxDomains;
      public string[] ForceDomains;
    }

    static void Need(bool value, string code) { if (!value) throw new IOException(code); }
    static Dictionary<string,object> Object(object value, string code) {
      var result = value as Dictionary<string,object>;
      Need(result != null, code); return result;
    }
    static object[] Array(object value, string code) {
      var result = value as object[];
      Need(result != null, code); return result;
    }
    static string Text(object value, string code) {
      var result = value as string;
      Need(result != null, code); return result;
    }
    static bool Boolean(object value, string code) {
      Need(value is bool, code); return (bool)value;
    }
    static int PositiveInteger(object value, int maximum, string code) {
      Need(value is int || value is long, code);
      long result = Convert.ToInt64(value, CultureInfo.InvariantCulture);
      Need(result > 0 && result <= maximum, code); return (int)result;
    }
    static Dictionary<string,object> DecodeTrusted(byte[] original, bool productContract) {
      Need(original != null && original.Length > 0 && original.Length <= 16384, "TUN_CONTRACT_SIZE");
      // Copy before decoding; a caller cannot mutate a byte array being parsed.
      var copy = (byte[])original.Clone();
      string json;
      try { json = new UTF8Encoding(false, true).GetString(copy); }
      catch (DecoderFallbackException) { throw new IOException("TUN_CONTRACT_UTF8"); }
      return productContract ? SafeJson.DecodeTrustedContract(json) : SafeJson.Decode(json);
    }
    static object ProductValue(Dictionary<string,object> product, object binding) {
      var names = Array(binding, "TUN_CONTRACT_BINDING");
      Need(names.Length > 0 && names.Length <= 8, "TUN_CONTRACT_BINDING");
      object current = product;
      foreach (var item in names) {
        string name = Text(item, "TUN_CONTRACT_BINDING");
        Need(Regex.IsMatch(name, "\\A[A-Za-z][A-Za-z0-9]*\\z", RegexOptions.CultureInvariant), "TUN_CONTRACT_BINDING");
        var next = Object(current, "TUN_PRODUCT_BINDING");
        Need(next.ContainsKey(name), "TUN_PRODUCT_BINDING"); current = next[name];
      }
      return current;
    }
    static void Catalog(object value, string code) {
      var values = Array(value, code); var seen = new HashSet<string>(StringComparer.Ordinal);
      Need(values.Length > 0 && values.Length <= 32, code);
      foreach (var item in values) {
        string text = Text(item, code);
        Need(Regex.IsMatch(text, "\\A[a-z][a-zA-Z0-9-]{0,31}\\z", RegexOptions.CultureInvariant) && seen.Add(text), code);
      }
    }
    static void RpcContract(object value) {
      var rpc = Object(value, "TUN_RPC_CONTRACT");
      PolicyGuard.Exact(rpc, new[] {"protocolVersion", "serviceVersion", "actions", "clientActions", "phases", "maxRequestBytes", "maxResponseBytes"});
      Need(PositiveInteger(rpc["protocolVersion"], 1, "TUN_RPC_PROTOCOL_VERSION") == 1, "TUN_RPC_PROTOCOL_VERSION");
      string version = Text(rpc["serviceVersion"], "TUN_RPC_SERVICE_VERSION");
      Need(version.Length <= 16 && Regex.IsMatch(version, "\\A(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)\\.(?:0|[1-9][0-9]*)\\z", RegexOptions.CultureInvariant), "TUN_RPC_SERVICE_VERSION");
      Catalog(rpc["actions"], "TUN_RPC_ACTIONS"); Catalog(rpc["clientActions"], "TUN_RPC_CLIENT_ACTIONS"); Catalog(rpc["phases"], "TUN_RPC_PHASES");
      int request = PositiveInteger(rpc["maxRequestBytes"], SafeJson.MaximumBytes, "TUN_RPC_REQUEST_LIMIT");
      PositiveInteger(rpc["maxResponseBytes"], request, "TUN_RPC_RESPONSE_LIMIT");
    }
    static Contract LoadContract(TrustedProfileContext context) {
      var wire = DecodeTrusted(context.ContractBytes, false);
      PolicyGuard.Exact(wire, new[] {"schemaVersion", "rpc", "captureModes", "policyFields", "productBindings"});
      Need(PositiveInteger(wire["schemaVersion"], 1, "TUN_CONTRACT_VERSION") == 1, "TUN_CONTRACT_VERSION");
      RpcContract(wire["rpc"]); Catalog(wire["captureModes"], "TUN_CAPTURE_MODES");
      var fieldValues = Array(wire["policyFields"], "TUN_CONTRACT_FIELDS");
      Need(fieldValues.Length == 6, "TUN_CONTRACT_FIELDS");
      var fields = new List<string>(); var unique = new HashSet<string>(StringComparer.Ordinal);
      foreach (var item in fieldValues) {
        string field = Text(item, "TUN_CONTRACT_FIELDS");
        Need(Regex.IsMatch(field, "\\A[a-z][A-Za-z0-9]{0,31}\\z", RegexOptions.CultureInvariant) && unique.Add(field), "TUN_CONTRACT_FIELDS");
        fields.Add(field);
      }
      var bindings = Object(wire["productBindings"], "TUN_CONTRACT_BINDINGS");
      PolicyGuard.Exact(bindings, new[] {"splitModes", "maxApps", "maxDomains", "forceDomains"});
      var product = DecodeTrusted(context.ProductContractBytes, true);
      Need(product.ContainsKey("schemaVersion") && PositiveInteger(product["schemaVersion"], 1, "TUN_PRODUCT_VERSION") == 1, "TUN_PRODUCT_VERSION");
      var modes = new HashSet<string>(StringComparer.Ordinal);
      foreach (var item in Array(ProductValue(product, bindings["splitModes"]), "TUN_PRODUCT_MODES")) {
        string mode = Text(item, "TUN_PRODUCT_MODES");
        // The catalog comes from the product contract. A newly catalogued mode
        // requires implemented semantics rather than silently becoming "off".
        Need(mode == "off" || mode == "bypass" || mode == "only", "TUN_PRODUCT_MODE_NOT_IMPLEMENTED");
        Need(modes.Add(mode), "TUN_PRODUCT_MODES");
      }
      Need(modes.Count == 3, "TUN_PRODUCT_MODES");
      int maxApps = PositiveInteger(ProductValue(product, bindings["maxApps"]), 2048, "TUN_PRODUCT_APP_LIMIT");
      int maxDomains = PositiveInteger(ProductValue(product, bindings["maxDomains"]), 4096, "TUN_PRODUCT_DOMAIN_LIMIT");
      var force = DomainList(ProductValue(product, bindings["forceDomains"]), maxDomains, "TUN_PRODUCT_FORCE_DOMAINS");
      return new Contract {Fields = fields.ToArray(), Modes = modes, MaxApps = maxApps, MaxDomains = maxDomains, ForceDomains = force};
    }
    static bool CanonicalDomain(string value) {
      if (String.IsNullOrEmpty(value) || value.Length > 253) return false;
      foreach (char c in value) if (c > 127) return false;
      string[] labels = value.Split('.');
      if (labels.Length < 2 || Regex.IsMatch(labels[labels.Length - 1], "\\A[0-9]+\\z", RegexOptions.CultureInvariant)) return false;
      foreach (string label in labels) if (!DomainLabel.IsMatch(label)) return false;
      return true;
    }
    static string[] StringList(object value, int maximum, bool domains, string code) {
      var values = Array(value, code);
      Need(values.Length <= maximum, code);
      var result = new List<string>(); var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      foreach (var item in values) {
        string text = Text(item, code);
        Need(domains ? CanonicalDomain(text) : text == text.Trim() && AppName.IsMatch(text), code);
        if (seen.Add(text)) result.Add(text);
      }
      return result.ToArray();
    }
    static string[] DomainList(object value, int maximum, string code) { return StringList(value, maximum, true, code); }
    static string[] Apps(object value, int maximum, string code) { return StringList(value, maximum, false, code); }
    static string ProcessRule(string app) { return "(PROCESS-NAME," + app + ")"; }
    static string ProcessRules(string[] apps) {
      var result = new List<string>(); foreach (string app in apps) result.Add(ProcessRule(app));
      return String.Join(",", result.ToArray());
    }
    static string TrustedBackendPath(string original) {
      Need(!String.IsNullOrEmpty(original) && original.Length <= 2048 && original.IndexOfAny(new[] {',', '\r', '\n', '\0', '"'}) < 0, "TUN_BACKEND_PATH");
      Need(original.Length > 3 && original[1] == ':' && original.IndexOf(':', 2) < 0 && !original.StartsWith("\\\\", StringComparison.Ordinal), "TUN_BACKEND_PATH");
      string full;
      try { full = PolicyGuard.FullPath(original); }
      catch { throw new IOException("TUN_BACKEND_PATH"); }
      Need(String.Equals(full, original, StringComparison.OrdinalIgnoreCase) && full.EndsWith(".exe", StringComparison.OrdinalIgnoreCase), "TUN_BACKEND_PATH");
      return full;
    }

    public static Dictionary<string,object> Build(Dictionary<string,object> policy, TrustedProfileContext context) {
      Need(context != null, "TUN_TRUSTED_CONTEXT_REQUIRED");
      var contract = LoadContract(context);
      PolicyGuard.Exact(policy, contract.Fields);
      // Only these policy values cross the unprivileged request boundary.
      Need(policy.ContainsKey("globalMode") && policy.ContainsKey("splitMode") && policy.ContainsKey("bypassApps") && policy.ContainsKey("onlyApps") && policy.ContainsKey("directDomains") && policy.ContainsKey("proxyDomains"), "TUN_CONTRACT_FIELDS");
      bool global = Boolean(policy["globalMode"], "TUN_GLOBAL_MODE");
      string mode = Text(policy["splitMode"], "TUN_SPLIT_MODE");
      Need(contract.Modes.Contains(mode), "TUN_SPLIT_MODE");
      string[] bypass = Apps(policy["bypassApps"], contract.MaxApps, "TUN_BYPASS_APPS");
      string[] only = Apps(policy["onlyApps"], contract.MaxApps, "TUN_ONLY_APPS");
      string[] direct = DomainList(policy["directDomains"], contract.MaxDomains, "TUN_DIRECT_DOMAINS");
      string[] proxy = DomainList(policy["proxyDomains"], contract.MaxDomains, "TUN_PROXY_DOMAINS");
      var directSet = new HashSet<string>(direct, StringComparer.OrdinalIgnoreCase);
      foreach (string domain in proxy) Need(!directSet.Contains(domain), "TUN_DOMAIN_RULE_CONFLICT");
      string backendPath = TrustedBackendPath(context.BackendImagePath);
      string device = context.DeviceName, secret = context.ControllerSecret;
      int controllerPort = context.ControllerPort, backendPort = context.BackendPort;
      Need(device != null && device == device.Trim() && Device.IsMatch(device), "TUN_DEVICE_NAME");
      Need(secret != null && secret.Length >= 32 && secret.Length <= 128, "TUN_CONTROLLER_SECRET");
      foreach (char c in secret) Need(c >= '!' && c <= '~', "TUN_CONTROLLER_SECRET");
      Need(controllerPort >= 1024 && controllerPort <= 65535 && backendPort >= 1024 && backendPort <= 65535 && controllerPort != backendPort, "TUN_PORTS");
      var rules = new List<string> {"PROCESS-PATH," + backendPath + ",DIRECT"};
      foreach (string domain in direct) rules.Add("DOMAIN-SUFFIX," + domain + ",DIRECT");
      foreach (string domain in proxy) rules.Add("DOMAIN-SUFFIX," + domain + "," + BackendName);
      if (mode == "bypass" && bypass.Length > 0) rules.Add(bypass.Length == 1 ? "PROCESS-NAME," + bypass[0] + ",DIRECT" : "OR,(" + ProcessRules(bypass) + "),DIRECT");
      else if (mode == "only" && only.Length > 0) {
        string inner = only.Length == 1 ? ProcessRule(only[0]) : "(OR,(" + ProcessRules(only) + "))";
        rules.Add("NOT,(" + inner + "),DIRECT");
      }
      if (!global) {
        foreach (string domain in contract.ForceDomains) rules.Add("DOMAIN-SUFFIX," + domain + "," + BackendName);
        if (context.GeoAvailable) rules.Add("GEOIP,CN,DIRECT");
      }
      rules.Add("MATCH," + BackendName);
      return new Dictionary<string,object>(StringComparer.Ordinal) {
        {"mixed-port", 0}, {"port", 0}, {"socks-port", 0}, {"redir-port", 0}, {"tproxy-port", 0},
        {"allow-lan", false}, {"bind-address", "127.0.0.1"}, {"ipv6", true}, {"mode", "rule"},
        {"log-level", "warning"}, {"find-process-mode", "always"}, {"geo-auto-update", false},
        {"external-controller", "127.0.0.1:" + controllerPort.ToString(CultureInfo.InvariantCulture)}, {"secret", secret},
        {"profile", new Dictionary<string,object> {{"store-selected", false}}},
        // Do not force sniffing over a known DNS mapping. Visible HTTP Host /
        // TLS or QUIC SNI can still help unmapped flows; encrypted names and
        // shared-address mappings do not provide exact website attribution.
        // This does not terminate TLS.
        {"sniffer", new Dictionary<string,object> {
          {"enable", true}, {"force-dns-mapping", false}, {"parse-pure-ip", true},
          {"sniff", new Dictionary<string,object> {
            {"HTTP", new Dictionary<string,object> {{"ports", new object[] {80, "8080-8880"}}, {"override-destination", false}}},
            {"TLS", new Dictionary<string,object> {{"ports", new[] {443, 8443}}, {"override-destination", false}}},
            {"QUIC", new Dictionary<string,object> {{"ports", new[] {443, 8443}}, {"override-destination", false}}}
          }}
        }},
        {"tun", new Dictionary<string,object> {
          {"enable", true}, {"device", device}, {"stack", "mips"}, {"auto-route", true},
          {"auto-detect-interface", true}, {"strict-route", true}, {"mtu", 1500},
          {"dns-hijack", new[] {"any:53", "tcp://any:53"}},
          {"inet6-address", new[] {"fdfe:dcba:9876::1/126"}}
        }},
        // Return real destination addresses so cached client answers remain
        // usable if the capture process loses its in-memory hostname mapping.
        // The native parser also derives the TUN adapter subnet from
        // fake-ip-range in redir-host mode; it does not mint fake DNS answers.
        {"dns", new Dictionary<string,object> {
          {"enable", true}, {"ipv6", false}, {"enhanced-mode", "redir-host"},
          {"fake-ip-range", "198.19.0.1/16"}, {"nameserver", new[] {DohResolver}},
          {"proxy-server-nameserver", new[] {DohResolver}}
        }},
        {"proxies", new object[] {new Dictionary<string,object> {
          {"name", BackendSocketName}, {"type", "socks5"}, {"server", "127.0.0.1"},
          {"port", backendPort}, {"udp", true}
        }}},
        // A fresh or reloaded capture profile is closed until the broker has
        // independently verified the backend and selects the socket member.
        {"proxy-groups", new object[] {new Dictionary<string,object> {
          {"name", BackendName}, {"type", "select"},
          {"proxies", new[] {"REJECT", BackendSocketName}}
        }}},
        {"rules", rules.ToArray()}
      };
    }

    public static string BuildJson(Dictionary<string,object> policy, TrustedProfileContext context) {
      var value = Build(policy, context);
      string result = new JavaScriptSerializer {MaxJsonLength = MaximumProfileBytes, RecursionLimit = 16}.Serialize(value);
      Need(Encoding.UTF8.GetByteCount(result) <= MaximumProfileBytes, "TUN_PROFILE_SIZE");
      return result;
    }
  }
}
