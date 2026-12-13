module vibe.odata.core;
import std.json;
import std.string : replace, join;
import std.conv : to;
import std.exception : enforce;

struct Query {
    string filter, select, orderby, expand;
    int top = -1, skip = -1;
    bool count;
    string encode() const {
        string[] pairs;
        foreach (key, value; ["$filter":filter, "$select":select, "$orderby":orderby, "$expand":expand])
            if (value.length) pairs ~= key ~ "=" ~ percentEncode(value);
        if (top >= 0) pairs ~= "$top=" ~ top.to!string;
        if (skip >= 0) pairs ~= "$skip=" ~ skip.to!string;
        if (count) pairs ~= "$count=true";
        return pairs.length ? "?" ~ pairs.join("&") : "";
    }
}
string percentEncode(string s) {
    immutable hex = "0123456789ABCDEF";
    string result;
    foreach (ubyte c; cast(const(ubyte)[])s) {
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') result ~= cast(char)c;
        else { result ~= '%'; result ~= hex[c >> 4]; result ~= hex[c & 15]; }
    }
    return result;
}
string stringKey(string s) { return "'" ~ percentEncode(s.replace("'", "''")) ~ "'"; }
void requireIdentifier(string s) {
    enforce(s.length > 0, "Empty identifier");
    foreach (i,c; s) enforce((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (i > 0 && c >= '0' && c <= '9'), "Invalid identifier");
}
class ODataError : Exception {
    int status;
    string payload;
    this(int status, string payload) { this.status = status; this.payload = payload; super("OData HTTP " ~ status.to!string); }
}
struct Page {
    JSONValue[] values;
    string nextLink;
    long count = -1;
    static Page parse(string body) {
        auto j = parseJSON(body);
        Page p;
        p.values = j["value"].array;
        if (auto v = "@odata.nextLink" in j.object) p.nextLink = v.str;
        if (auto v = "@odata.count" in j.object) p.count = v.integer;
        return p;
    }
}
unittest {
    assert(percentEncode("a b&") == "a%20b%26");
    assert(stringKey("O'Neil") == "'O%27%27Neil'");
    assert(Page.parse(`{"value":[],"@odata.count":0}`).count == 0);
}
