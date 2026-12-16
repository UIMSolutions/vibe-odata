module vibe.odata.operation.registry;
import vibe.odata.edm.model : EdmProperty;
import vibe.odata.core : requireIdentifier, ODataError;
import std.json;
import std.algorithm : canFind;
import std.math : isFinite;
import std.exception : enforce, assertThrown;

enum OperationKind { action, function_ }
struct OperationDefinition {
    string name;
    OperationKind kind;
    EdmProperty[] parameters;
    // Empty return type denotes a void action.
    string returnType;
    bool returnNullable;
}
alias OperationHandler = JSONValue delegate(JSONValue);

private bool supported(string type) {
    return ["Edm.String","Edm.Boolean","Edm.Byte","Edm.SByte","Edm.Int16",
            "Edm.Int32","Edm.Int64","Edm.Single","Edm.Double"].canFind(type);
}
private bool valid(JSONValue v, string type, bool nullable) {
    if (v.type == JSONType.null_) return nullable;
    if (type == "Edm.String") return v.type == JSONType.string;
    if (type == "Edm.Boolean") return v.type == JSONType.true_ || v.type == JSONType.false_;
    if (type == "Edm.Single" || type == "Edm.Double") {
        if (v.type == JSONType.integer) return true;
        return v.type == JSONType.float_ && isFinite(v.floating) &&
            (type != "Edm.Single" || (v.floating >= -float.max && v.floating <= float.max));
    }
    if (v.type != JSONType.integer) return false;
    auto n = v.integer;
    switch (type) {
        case "Edm.Byte": return n >= 0 && n <= 255;
        case "Edm.SByte": return n >= -128 && n <= 127;
        case "Edm.Int16": return n >= short.min && n <= short.max;
        case "Edm.Int32": return n >= int.min && n <= int.max;
        case "Edm.Int64": return true;
        default: return false;
    }
}
void validateOperation(const OperationDefinition def) {
    requireIdentifier(def.name);
    enforce(def.kind == OperationKind.action || def.kind == OperationKind.function_, "Invalid operation kind");
    enforce(def.parameters.length <= 64, "Too many operation parameters");
    bool[string] seen;
    foreach (p; def.parameters) {
        requireIdentifier(p.name);
        enforce(!(p.name in seen) && supported(p.type) && !p.key && p.maxLength == -1,
                "Invalid or duplicate parameter");
        seen[p.name] = true;
    }
    enforce(supported(def.returnType) ||
        (def.kind == OperationKind.action && !def.returnType.length && !def.returnNullable),
        "Invalid operation return type");
}
private struct Entry {
    OperationDefinition definition;
    OperationHandler handler;
}
// Register during initialization. Invoke from a single execution thread.
// Functions must be side-effect-free by application contract; delegates
// are not sandboxed and cannot be proven pure by this registry.
final class OperationRegistry {
    private Entry[string] entries;
    void add(OperationDefinition def, OperationHandler handler) {
        validateOperation(def);
        enforce(handler !is null && !(def.name in entries), "Duplicate operation or missing handler");
        def.parameters = def.parameters.dup;
        entries[def.name] = Entry(def, handler);
    }
    OperationDefinition[] definitions() {
        import std.algorithm : sort;
        auto names = entries.keys;
        names.sort();
        OperationDefinition[] result;
        foreach (name; names) result ~= describe(name);
        return result;
    }
    OperationDefinition describe(string name) {
        auto entry = name in entries;
        if (entry is null) throw new ODataError(404,"Unknown operation");
        auto def = entry.definition;
        def.parameters = def.parameters.dup;
        return def;
    }
    JSONValue invoke(string name, OperationKind kind, JSONValue args) {
        auto def = describe(name);
        if (def.kind != kind) throw new ODataError(405,"Incorrect operation kind");
        if (args.type != JSONType.object || args.object.length != def.parameters.length)
            throw new ODataError(400,"Invalid parameter object");
        foreach (p; def.parameters) {
            auto v = p.name in args.object;
            if (v is null || !valid(*v,p.type,p.nullable))
                throw new ODataError(400,"Invalid parameter");
        }
        auto result = entries[name].handler(args);
        if (def.returnType.length ?
            !valid(result,def.returnType,def.returnNullable) : result.type != JSONType.null_)
            throw new ODataError(500,"Invalid operation result");
        return result;
    }
}
unittest {
    auto registry = new OperationRegistry;
    int calls;
    OperationDefinition def = OperationDefinition("Available",OperationKind.function_,
        [EdmProperty("ID","Edm.Int32")],"Edm.Boolean");
    registry.add(def, (JSONValue args) { ++calls; return JSONValue(args["ID"].integer > 0); });
    assert(registry.invoke("Available",OperationKind.function_,parseJSON(`{"ID":1}`)).type == JSONType.true_);
    assertThrown!ODataError(registry.invoke("Available",OperationKind.action,parseJSON(`{"ID":1}`)));
    assertThrown!ODataError(registry.invoke("Available",OperationKind.function_,parseJSON(`{"ID":2147483648}`)));
    assertThrown!ODataError(registry.invoke("Available",OperationKind.function_,parseJSON(`{"ID":null}`)));
    assertThrown!ODataError(registry.invoke("Available",OperationKind.function_,parseJSON(`{"ID":1,"Extra":2}`)));
    assert(calls == 1);
    assertThrown(registry.add(def,(JSONValue args) { return JSONValue(false); }));
    auto copy = registry.describe("Available"); copy.parameters[0].name = "Changed";
    assert(registry.describe("Available").parameters[0].name == "ID");
    registry.add(OperationDefinition("Release",OperationKind.action,[],""),
        (JSONValue args) { ++calls; return JSONValue(null); });
    assert(registry.invoke("Release",OperationKind.action,parseJSON("{}")).type == JSONType.null_);
    assert(calls == 2);
    auto definitions = registry.definitions();
    assert(definitions.length == 2 && definitions[0].name == "Available" && definitions[1].name == "Release");
    definitions[0].parameters[0].name = "Changed";
    assert(registry.describe("Available").parameters[0].name == "ID");
    registry.add(OperationDefinition("Bad",OperationKind.function_,[],"Edm.Int32"),
        (JSONValue args) { return JSONValue("wrong"); });
    assertThrown!ODataError(registry.invoke("Bad",OperationKind.function_,parseJSON("{}")));
}
