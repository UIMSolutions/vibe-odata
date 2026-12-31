module vibe.odata.core;
import std.json;
import std.string : replace, join;
import std.conv : to;
import std.exception : enforce;

struct Query {
    string filter, select, orderby, expand;
    int top = -1, skip = -1;
    bool count;
    /// Client-side forwarding to remote OData services. Search syntax and
    /// custom option meaning are the remote service's responsibility.
    string search;
    string[string] customOptions;
    string encode() const {
        import std.algorithm : sort;
        enforce(top >= -1 && skip >= -1, "Invalid paging");
        enforce(search.length <= 4096 && customOptions.length <= 32,
            "Client query option limit");
        string[] pairs;
        auto values = [filter, select, orderby, expand, search];
        foreach (i, key; ["$filter", "$select", "$orderby", "$expand", "$search"])
            if (values[i].length) pairs ~= key ~ "=" ~ percentEncode(values[i]);
        if (top >= 0) pairs ~= "$top=" ~ top.to!string;
        if (skip >= 0) pairs ~= "$skip=" ~ skip.to!string;
        if (count) pairs ~= "$count=true";
        auto names = customOptions.keys;
        sort(names);
        foreach (name; names) {
            // Deliberately restrict names to the existing ASCII identifier
            // profile: no reserved $/@ prefixes, separators or URI escapes.
            requireIdentifier(name);
            auto value = customOptions[name];
            enforce(name.length <= 128 && value.length <= 4096,
                "Custom query option limit");
            pairs ~= name ~ "=" ~ percentEncode(value);
        }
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

unittest {
    import std.exception : assertThrown;
    Query q;
    assert(q.encode() == "");
    q.filter = "ID gt 0";
    q.top = 0;
    q.skip = 0;
    q.count = true;
    q.search = "red & blue";
    q.customOptions = ["mode":"a b#", "lang":"de&$top=0"];
    assert(q.encode() == "?$filter=ID%20gt%200&$search=red%20%26%20blue" ~
        "&$top=0&$skip=0&$count=true&lang=de%26%24top%3D0&mode=a%20b%23");

    q.customOptions = ["culture":""];
    assert(q.encode() == "?$filter=ID%20gt%200&$search=red%20%26%20blue" ~
        "&$top=0&$skip=0&$count=true&culture=");
    foreach (name; ["", "$top", "@alias", "x&y", "x=y", "x%20", "a#b"]) {
        q.customOptions = [name:"1"];
        assertThrown(q.encode());
    }
    q = Query.init;
    q.customOptions["a"] = (new char[4097]).idup;
    assertThrown(q.encode());
    q = Query.init;
    q.search = (new char[4097]).idup;
    assertThrown(q.encode());
    q = Query.init;
    q.top = -2;
    assertThrown(q.encode());
    q = Query.init;
    q.skip = -2;
    assertThrown(q.encode());
    q = Query.init;
    foreach (i; 0 .. 33) q.customOptions["a" ~ i.to!string] = "x";
    assertThrown(q.encode());
}
