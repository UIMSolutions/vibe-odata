module vibe.odata.entity.key;
import vibe.odata.edm.model;
import vibe.odata.core : stringKey;
import std.json;
import std.conv : to;
import std.exception : enforce, assertThrown;
import std.string : join;
import std.algorithm : canFind;

// Input is the once-decoded router suffix, including parentheses.
JSONValue parseEntityKey(string suffix, EdmEntity entity) {
    enforce(suffix.length >= 3 && suffix.length <= 4096 && suffix[0] == '(' && suffix[$-1] == ')', "Invalid key");
    auto text = suffix[1 .. $-1];
    EdmProperty[] keys;
    foreach (p; entity.properties) if (p.key) keys ~= p;
    size_t pos;
    JSONValue[string] result;
    string readName() {
        auto start = pos;
        while (pos < text.length && text[pos] != '=') {
            enforce(text[pos] != ',' && text[pos] != '\'', "Expected key name");
            ++pos;
        }
        enforce(pos < text.length && pos > start, "Expected named key");
        auto name = text[start .. pos]; ++pos; return name;
    }
    JSONValue literal(EdmProperty p) {
        if (p.type == "Edm.String") {
            enforce(pos < text.length && text[pos++] == '\'', "Expected string key");
            string value;
            while (pos < text.length) {
                auto c = text[pos++];
                if (c == '\'') {
                    if (pos < text.length && text[pos] == '\'') { ++pos; value ~= c; }
                    else return JSONValue(value);
                } else { enforce(c >= 32, "Invalid key character"); value ~= c; }
            }
            throw new Exception("Unterminated key");
        }
        auto start = pos;
        while (pos < text.length && text[pos] != ',') ++pos;
        auto raw = text[start .. pos];
        if (p.type == "Edm.Boolean") {
            enforce(raw == "true" || raw == "false", "Invalid boolean key");
            return JSONValue(raw == "true");
        }
        enforce(["Edm.Byte","Edm.SByte","Edm.Int16","Edm.Int32","Edm.Int64"].canFind(p.type), "Unsupported key type");
        enforce(raw.length > 0, "Empty integer key");
        foreach (i,c; raw) enforce((c >= '0' && c <= '9') || (i == 0 && c == '-'), "Invalid integer key");
        return JSONValue(raw.to!long);
    }
    enforce(keys.length > 0, "Missing key schema");
    // A single key may be positional or named. A quoted string may contain '='.
    bool named = keys.length > 1;
    if (!named && text[0] != '\'') {
        foreach (p; keys) if (text.length > p.name.length && text[0 .. p.name.length] == p.name && text[p.name.length] == '=') named = true;
    }
    if (!named) result[keys[0].name] = literal(keys[0]);
    else while (true) {
        auto name = readName();
        bool found;
        foreach (p; keys) if (p.name == name) {
            enforce(!(name in result), "Duplicate key");
            result[name] = literal(p); found = true; break;
        }
        enforce(found, "Unknown key");
        if (pos == text.length) break;
        enforce(text[pos++] == ',' && pos < text.length, "Invalid key separator");
    }
    enforce(pos == text.length && result.length == keys.length, "Incomplete key");
    return JSONValue(result);
}
string formatEntityKey(EdmEntity entity, JSONValue payload) {
    string[] parts;
    string[] names;
    foreach (p; entity.properties) if (p.key) {
        auto v = payload[p.name];
        names ~= p.name;
        parts ~= p.type == "Edm.String" ? stringKey(v.str) : v.toString();
    }
    enforce(parts.length > 0, "Missing key schema");
    if (parts.length > 1) foreach (i, ref part; parts) part = names[i] ~ "=" ~ part;
    return "(" ~ parts.join(",") ~ ")";
}
unittest {
    auto e = EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true),EdmProperty("Site","Edm.String",true)]);
    auto k = parseEntityKey("(Site='O''Neil,a=b',ID=7)",e);
    assert(k["ID"].integer == 7 && k["Site"].str == "O'Neil,a=b");
    assert(formatEntityKey(e,k) == "(ID=7,Site='O%27%27Neil%2Ca%3Db')");
    assertThrown(parseEntityKey("(ID=7,ID=8)",e));
    assertThrown(parseEntityKey("(ID=7)",e));
    assertThrown(parseEntityKey("(ID=7,Site='x',)",e));
    e.properties = e.properties[0..1];
    assert(parseEntityKey("(7)",e)["ID"].integer == 7);
    assert(parseEntityKey("(ID=7)",e)["ID"].integer == 7);
}
