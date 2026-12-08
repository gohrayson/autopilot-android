// Pure, bounded wire-data primitives. No process, pipe, filesystem, driver or
// network operation is exposed by this file. The existing protection broker is
// deliberately unchanged.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace Autopilot.Tun {
  public static class PolicyGuard {
    public static void Exact(Dictionary<string,object> value, string[] keys) {
      if (value == null || keys == null || value.Count != keys.Length) throw new IOException("INVALID_FIELDS");
      var seen = new HashSet<string>(StringComparer.Ordinal);
      foreach (string key in keys) if (key == null || !seen.Add(key) || !value.ContainsKey(key)) throw new IOException("INVALID_FIELDS");
    }
    public static string Text(Dictionary<string,object> value, string key, int maximum) {
      object item;
      if (value == null || !value.TryGetValue(key, out item) || !(item is string) || ((string)item).Length == 0 || ((string)item).Length > maximum || Regex.IsMatch((string)item, "[\\x00-\\x1f\\x7f]", RegexOptions.CultureInvariant)) throw new IOException("INVALID_FIELD");
      return (string)item;
    }
    public static int Number(Dictionary<string,object> value, string key) {
      object item;
      if (value == null || !value.TryGetValue(key, out item) || (!(item is int) && !(item is long))) throw new IOException("INVALID_FIELD");
      long number = Convert.ToInt64(item, CultureInfo.InvariantCulture);
      if (number < 1 || number > Int32.MaxValue) throw new IOException("INVALID_FIELD");
      return (int)number;
    }
    public static bool Boolean(Dictionary<string,object> value, string key) {
      object item;
      if (value == null || !value.TryGetValue(key, out item) || !(item is bool)) throw new IOException("INVALID_FIELD");
      return (bool)item;
    }
    public static string FullPath(string path) {
      if (String.IsNullOrEmpty(path) || path.Length > 2048 || path.IndexOf('\0') >= 0 || path.StartsWith("\\\\", StringComparison.Ordinal) || path.IndexOf(':') != 1) throw new IOException("INVALID_PATH");
      string full = Path.GetFullPath(path);
      if (!String.Equals(path, full, StringComparison.OrdinalIgnoreCase)) throw new IOException("NONCANONICAL_PATH");
      return full.TrimEnd('\\');
    }
  }

  public static class SafeJson {
    public const int MaximumBytes = 524288;
    public const int DefaultBytes = 16384;
    public const int NativeResponseMaximumBytes = 4194304;

    // This grammar retains the protection broker's strict data-only parser:
    // duplicate keys and __type metadata fail, numbers are Int64 integers only,
    // raw control characters/deep nesting/trailing material are rejected.
    sealed class Parser {
      readonly string text; readonly bool trustedContractNumbers; int at;
      public Parser(string value, bool allowTrustedContractNumbers) { text = value; trustedContractNumbers = allowTrustedContractNumbers; }
      void Space() { while (at < text.Length && (text[at] == ' ' || text[at] == '\r' || text[at] == '\n' || text[at] == '\t')) at++; }
      char Next() { if (at >= text.Length) throw new IOException("JSON_SYNTAX"); return text[at++]; }
      string String() {
        if (Next() != '"') throw new IOException("JSON_SYNTAX");
        var result = new StringBuilder();
        while (at < text.Length) {
          char c = Next();
          if (c == '"') return result.ToString();
          if (c < ' ') throw new IOException("JSON_SYNTAX");
          if (c == '\\') {
            char escape = Next();
            switch (escape) {
              case '"': case '\\': case '/': c = escape; break;
              case 'b': c = '\b'; break; case 'f': c = '\f'; break;
              case 'n': c = '\n'; break; case 'r': c = '\r'; break; case 't': c = '\t'; break;
              case 'u':
                int code = 0;
                for (int i = 0; i < 4; i++) {
                  char h = Next();
                  int n = h >= '0' && h <= '9' ? h - '0' : h >= 'a' && h <= 'f' ? h - 'a' + 10 : h >= 'A' && h <= 'F' ? h - 'A' + 10 : -1;
                  if (n < 0) throw new IOException("JSON_SYNTAX"); code = code * 16 + n;
                }
                c = (char)code; break;
              default: throw new IOException("JSON_SYNTAX");
            }
          }
          result.Append(c);
        }
        throw new IOException("JSON_SYNTAX");
      }
      object Value(int depth) {
        if (depth > 16) throw new IOException("JSON_DEPTH");
        Space(); if (at >= text.Length) throw new IOException("JSON_SYNTAX");
        char c = text[at];
        if (c == '"') return String();
        if (c == '{') {
          at++; var value = new Dictionary<string,object>(StringComparer.Ordinal); Space();
          if (at < text.Length && text[at] == '}') { at++; return value; }
          while (true) {
            Space(); string key = String();
            if (key == "__type") throw new IOException("JSON_TYPE_METADATA");
            if (value.ContainsKey(key)) throw new IOException("JSON_DUPLICATE_KEY");
            Space(); if (Next() != ':') throw new IOException("JSON_SYNTAX");
            value.Add(key, Value(depth + 1)); Space(); char end = Next();
            if (end == '}') return value;
            if (end != ',') throw new IOException("JSON_SYNTAX");
          }
        }
        if (c == '[') {
          at++; var value = new List<object>(); Space();
          if (at < text.Length && text[at] == ']') { at++; return value.ToArray(); }
          while (true) {
            value.Add(Value(depth + 1)); Space(); char end = Next();
            if (end == ']') return value.ToArray();
            if (end != ',') throw new IOException("JSON_SYNTAX");
          }
        }
        foreach (string literal in new[] {"true", "false", "null"}) {
          if (at + literal.Length <= text.Length && text.Substring(at, literal.Length) == literal) {
            at += literal.Length; return literal == "null" ? null : (object)(literal == "true");
          }
        }
        int start = at;
        if (c == '-') at++;
        if (at >= text.Length || text[at] < '0' || text[at] > '9') throw new IOException("JSON_SYNTAX");
        if (text[at] == '0') at++; else while (at < text.Length && text[at] >= '0' && text[at] <= '9') at++;
        if (trustedContractNumbers && at < text.Length && (text[at] == '.' || text[at] == 'e' || text[at] == 'E')) {
          if (text[at] == '.') {
            at++; int fraction = at;
            while (at < text.Length && text[at] >= '0' && text[at] <= '9') at++;
            if (at == fraction) throw new IOException("JSON_SYNTAX");
          }
          int mantissaEnd = at;
          if (at < text.Length && (text[at] == 'e' || text[at] == 'E')) {
            at++; if (at < text.Length && (text[at] == '+' || text[at] == '-')) at++;
            int exponent = at;
            while (at < text.Length && text[at] >= '0' && text[at] <= '9') at++;
            if (at == exponent) throw new IOException("JSON_SYNTAX");
          }
          decimal fractionNumber;
          string raw = text.Substring(start, at - start);
          if (!Decimal.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out fractionNumber) ||
              (fractionNumber == Decimal.Zero && Regex.IsMatch(text.Substring(start, mantissaEnd - start), "[1-9]", RegexOptions.CultureInvariant))) throw new IOException("JSON_NUMBER");
          return fractionNumber;
        }
        long number;
        if (!Int64.TryParse(text.Substring(start, at - start), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out number)) throw new IOException("JSON_NUMBER");
        return number;
      }
      public object Parse() {
        object value = Value(0); Space();
        if (at != text.Length) throw new IOException("JSON_SYNTAX"); return value;
      }
    }

    static void Bound(int maximum) { if (maximum < 1 || maximum > MaximumBytes) throw new IOException("JSON_SIZE_LIMIT"); }
    public static Dictionary<string,object> Decode(string value, int maxBytes = DefaultBytes) {
      return DecodeData(value, maxBytes, false);
    }
    // Only hash-verified trusted contract artifacts may use this method. The
    // product contract contains fractional policy weights; RPC Decode above
    // deliberately retains its integer-only grammar and never coerces them.
    public static Dictionary<string,object> DecodeTrustedContract(string value, int maxBytes = DefaultBytes) {
      return DecodeData(value, maxBytes, true);
    }
    // Only responses from the pinned owned native controller may enter here.
    // Busy connection snapshots have a separate bound; this does not enlarge
    // any caller RPC, policy, profile, response frame or trusted-contract limit.
    public static Dictionary<string,object> DecodeNativeResponse(string value) {
      if (value == null || Encoding.UTF8.GetByteCount(value) > NativeResponseMaximumBytes) throw new IOException("NATIVE_RESPONSE_SIZE");
      var result = new Parser(value, false).Parse() as Dictionary<string,object>;
      if (result == null) throw new IOException("NATIVE_RESPONSE_OBJECT"); return result;
    }
    static Dictionary<string,object> DecodeData(string value, int maxBytes, bool trustedContractNumbers) {
      Bound(maxBytes);
      if (value == null || Encoding.UTF8.GetByteCount(value) > maxBytes) throw new IOException("REQUEST_SIZE");
      var result = new Parser(value, trustedContractNumbers).Parse() as Dictionary<string,object>;
      if (result == null) throw new IOException("REQUEST_OBJECT"); return result;
    }
    public static byte[] Encode(object value, int maxBytes = DefaultBytes) {
      Bound(maxBytes);
      string json = new JavaScriptSerializer {MaxJsonLength = maxBytes, RecursionLimit = 16}.Serialize(value);
      byte[] bytes = Encoding.UTF8.GetBytes(json);
      if (bytes.Length > maxBytes) throw new IOException("RESPONSE_SIZE"); return bytes;
    }
  }
}
