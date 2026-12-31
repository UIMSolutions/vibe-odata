module vibe.odata.operation.client;
import vibe.odata.client : ODataClient;
import vibe.odata.core : requireIdentifier, stringKey, percentEncode;
import vibe.http.common : HTTPMethod;
import std.json;
import std.algorithm : sort;
import std.string : join;
import std.exception : enforce, assertThrown;
import std.math : isFinite;

// Only named primitive arguments in the currently supported profile.
string functionPath(string name, JSONValue[string] args) {
    requireIdentifier(name);
    enforce(args.length <= 64, "Too many arguments");
    auto names = args.keys;
    names.sort();
    string[] parts;
    foreach (key; names) {
        requireIdentifier(key);
        auto v = args[key];
        string literal;
        switch (v.type) {
            case JSONType.string: literal = stringKey(v.str); break;
            case JSONType.float_:
                enforce(isFinite(v.floating), "Nonfinite argument");
                goto case;
            case JSONType.integer: case JSONType.true_: case JSONType.false_: case JSONType.null_:
                literal = percentEncode(v.toString()); break;
            default: throw new Exception("Expected scalar argument");
        }
        parts ~= key ~ "=" ~ literal;
    }
    auto path = name ~ "(" ~ parts.join(",") ~ ")";
    enforce(path.length <= 4096, "Function path too long");
    return path;
}
private JSONValue unwrap(string body) {
    auto doc = parseJSON(body);
    enforce(doc.type == JSONType.object && "value" in doc.object, "Expected operation result");
    return doc["value"];
}
JSONValue invokeFunction(ODataClient client, string name, JSONValue[string] args = null) {
    enforce(client !is null, "Missing client");
    return unwrap(client.request(HTTPMethod.GET,functionPath(name,args)));
}
JSONValue invokeAction(ODataClient client, string name, JSONValue[string] args = null) {
    enforce(client !is null, "Missing client");
    requireIdentifier(name);
    enforce(args.length <= 64, "Too many arguments");
    foreach (key; args.keys) requireIdentifier(key);
    auto body = args.length ? JSONValue(args).toString() : "{}";
    enforce(body.length <= 1024*1024, "Action body too large");
    auto response = client.request(HTTPMethod.POST,name,body);
    return response.length ? unwrap(response) : JSONValue(null);
}
// Strict scalar conversion; avoid silent truncation or truthiness.
T operationValue(T)(JSONValue v) {
    static if (is(T == string)) {
        enforce(v.type == JSONType.string, "Expected string");
        return v.str;
    } else static if (is(T == bool)) {
        enforce(v.type == JSONType.true_ || v.type == JSONType.false_, "Expected boolean");
        return v.type == JSONType.true_;
    } else static if (is(T == float) || is(T == double)) {
        enforce(v.type == JSONType.integer || v.type == JSONType.float_, "Expected number");
        double n = v.type == JSONType.integer ? cast(double)v.integer : v.floating;
        enforce(isFinite(n) && n >= -T.max && n <= T.max, "Number out of range");
        return cast(T)n;
    } else static if (is(T == byte) || is(T == ubyte) || is(T == short) || is(T == int) || is(T == long)) {
        enforce(v.type == JSONType.integer, "Expected integer");
        auto n = v.integer;
        enforce(n >= T.min && n <= T.max, "Integer out of range");
        return cast(T)n;
    } else static assert(false, "Unsupported operation result type");
}
T invokeFunction(T)(ODataClient client, string name, JSONValue[string] args = null) {
    return operationValue!T(invokeFunction(client,name,args));
}
T invokeAction(T)(ODataClient client, string name, JSONValue[string] args = null) {
    return operationValue!T(invokeAction(client,name,args));
}
unittest {
    assert(functionPath("Check",["Z":JSONValue("O'Neil/a?"),"ID":JSONValue(7)]) ==
        "Check(ID=7,Z='O%27%27Neil%2Fa%3F')");
    assert(functionPath("Check",null) == "Check()");
    assertThrown(functionPath("../bad",null));
    assertThrown(functionPath("Check",["bad&":JSONValue(1)]));
    assertThrown(functionPath("Check",["ID":parseJSON("[]")]));
    assert(operationValue!bool(JSONValue(true)));
    assert(operationValue!int(JSONValue(7)) == 7);
    assertThrown(operationValue!byte(JSONValue(128)));
    assertThrown(operationValue!bool(JSONValue(1)));
    assertThrown(unwrap("{}"));
}

unittest {
    import std.meta : AliasSeq;
    static foreach (T; AliasSeq!(byte, ubyte, short, int, long)) {{
        assert(operationValue!T(JSONValue(cast(long)T.min)) == T.min);
        assert(operationValue!T(JSONValue(cast(long)T.max)) == T.max);
        static if (!is(T == long)) {
            assertThrown(operationValue!T(JSONValue(cast(long)T.min - 1)));
            assertThrown(operationValue!T(JSONValue(cast(long)T.max + 1)));
        }
        assertThrown(operationValue!T(JSONValue(1.5)));
    }}
    assert(operationValue!float(JSONValue(cast(double)float.max)) == float.max);
    assertThrown(operationValue!float(JSONValue(double.max)));
    assertThrown(operationValue!float(JSONValue(-double.max)));
    assertThrown(operationValue!double(JSONValue(double.infinity)));
    assertThrown(operationValue!double(JSONValue(double.nan)));
    assertThrown(functionPath("Check", ["ID": JSONValue(double.infinity)]));
}
