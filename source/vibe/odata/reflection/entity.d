module vibe.odata.reflection.entity;
import vibe.odata.edm.model;
import vibe.odata.edm.annotations;
import std.traits : hasUDA, getUDAs, Unqual;
import std.json;
import std.exception : enforce;
import std.math : isFinite;

string edmType(T)() {
    alias U = Unqual!T;
    static if (is(U == string)) return "Edm.String";
    else static if (is(U == bool)) return "Edm.Boolean";
    else static if (is(U == byte)) return "Edm.SByte";
    else static if (is(U == ubyte)) return "Edm.Byte";
    else static if (is(U == short)) return "Edm.Int16";
    else static if (is(U == int)) return "Edm.Int32";
    else static if (is(U == long)) return "Edm.Int64";
    else static if (is(U == float)) return "Edm.Single";
    else static if (is(U == double)) return "Edm.Double";
    else static assert(false, "Unsupported OData field type: " ~ T.stringof);
}
EdmEntity describeEntity(T)() {
    static assert(is(T == struct), "Expected a struct entity");
    static assert(hasUDA!(T, ODataEntity), "Missing @ODataEntity");
    enum entity = getUDAs!(T, ODataEntity)[0];
    EdmEntity result;
    result.name = __traits(identifier, T);
    result.setName = entity.setName;
    static foreach (i; 0 .. T.tupleof.length) {{
        alias field = T.tupleof[i];
        static if (hasUDA!(field, ODataProperty)) {
            enum annotation = getUDAs!(field, ODataProperty)[0];
            EdmProperty p;
            p.name = annotation.name.length ? annotation.name : __traits(identifier, field);
            p.type = edmType!(typeof(field))();
            p.key = hasUDA!(field, ODataKey);
            p.nullable = false;
            static if (hasUDA!(field, ODataMaxLength)) p.maxLength = getUDAs!(field, ODataMaxLength)[0].value;
            result.properties ~= p;
        }
    }}
    return result;
}
JSONValue encodeEntity(T)(T value) {
    auto description = describeEntity!T();
    EdmModel model;
    model.entities ~= description;
    model.validate();
    JSONValue[string] obj;
    size_t index;
    static foreach (i; 0 .. T.tupleof.length) {{
        alias field = T.tupleof[i];
        static if (hasUDA!(field, ODataProperty)) {
            auto p = description.properties[index++];
            auto v = value.tupleof[i];
            static if (is(typeof(v) == float) || is(typeof(v) == double)) enforce(isFinite(v), "Non-finite number unsupported");
            obj[p.name] = JSONValue(v);
        }
    }}
    return JSONValue(obj);
}
unittest {
    @ODataEntity("Products") struct Product {
        @ODataProperty("ID") @ODataKey() int id;
        @ODataProperty("Name") @ODataMaxLength(80) string name;
        string secret;
    }
    auto e = describeEntity!Product();
    assert(e.properties.length == 2 && e.properties[0].key);
    auto j = encodeEntity(Product(1, "Notebook", "hidden"));
    assert(j["ID"].integer == 1 && !("secret" in j.object));
}
