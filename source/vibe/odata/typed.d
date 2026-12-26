module vibe.odata.typed;
import vibe.odata.client;
import vibe.odata.core;
import vibe.odata.reflection.entity;
import vibe.odata.edm.annotations;
import vibe.odata.entity.key;
import vibe.odata.edm.model;
import std.json;
import std.traits : hasUDA;
import std.exception : enforce, assertThrown;
import std.math : isFinite;

T decodeEntity(T)(JSONValue json) {
    auto schema = describeEntity!T();
    enforce(json.type == JSONType.object, "Expected entity object");
    T result;
    size_t index;
    static foreach (i, field; T.tupleof) {{
        static if (hasUDA!(field, ODataProperty)) {
            alias F = typeof(result.tupleof[i]);
            auto p = schema.properties[index++];
            auto v = p.name in json.object;
            enforce(v !is null, "Missing mapped property: " ~ p.name);
            static if (is(F == string)) {
                enforce(v.type == JSONType.string, "Expected string");
                result.tupleof[i] = v.str;
            } else static if (is(F == bool)) {
                enforce(v.type == JSONType.true_ || v.type == JSONType.false_, "Expected boolean");
                result.tupleof[i] = v.type == JSONType.true_;
            } else static if (is(F == float) || is(F == double)) {
                enforce(v.type == JSONType.float_ || v.type == JSONType.integer, "Expected number");
                double n = v.type == JSONType.integer ? cast(double)v.integer : v.floating;
                enforce(isFinite(n) && n >= -F.max && n <= F.max, "Number out of range");
                result.tupleof[i] = cast(F)n;
            } else {
                enforce(v.type == JSONType.integer, "Expected integer");
                auto n = v.integer;
                enforce(n >= F.min && n <= F.max, "Integer out of range");
                result.tupleof[i] = cast(F)n;
            }
        }
    }}
    return result;
}
struct TypedEntity(T) {
    T value;
    string etag;
}
TypedEntity!T decodeTypedEntity(T)(JSONValue json) {
    TypedEntity!T result;
    result.value = decodeEntity!T(json);
    if (auto v = "@odata.etag" in json.object) result.etag = v.str;
    return result;
}
struct TypedPage(T) {
    TypedEntity!T[] values;
    string nextLink;
    long count = -1;
}
TypedPage!T decodeTypedPage(T)(Page page) {
    TypedPage!T result;
    result.nextLink = page.nextLink;
    result.count = page.count;
    foreach (row; page.values) result.values ~= decodeTypedEntity!T(row);
    return result;
}
struct TypedEntitySet(T) {
    private ODataClient client;
    private EdmEntity schema;
    private Query query;
    this(ODataClient client, string setName = "") {
        enforce(client !is null, "Missing client");
        this.client = client;
        schema = describeEntity!T();
        if (setName.length) schema.setName = setName;
        EdmModel model; model.entities ~= schema; model.validate();
    }
    TypedEntitySet filter(string expression) {
        auto copy = this; copy.query.filter = expression; return copy;
    }
    /// Forward a raw search expression to a supporting remote service.
    TypedEntitySet search(string expression) {
        auto copy = this; copy.query.search = expression; return copy;
    }
    /// Copy on write: branching a typed query must not mutate its origin.
    TypedEntitySet customOption(string name, string value) {
        requireIdentifier(name);
        auto copy = this; copy.query.customOptions = query.customOptions.dup;
        copy.query.customOptions[name] = value; return copy;
    }
    TypedEntitySet orderBy(string expression) {
        auto copy = this; copy.query.orderby = expression; return copy;
    }
    TypedEntitySet top(int n) {
        enforce(n >= 0, "Invalid top"); auto copy = this; copy.query.top = n; return copy;
    }
    TypedEntitySet skip(int n) {
        enforce(n >= 0, "Invalid skip"); auto copy = this; copy.query.skip = n; return copy;
    }
    TypedEntitySet count(bool enabled = true) {
        auto copy = this; copy.query.count = enabled; return copy;
    }
    TypedPage!T execute() {
        return decodeTypedPage!T(client.list(schema.setName, query));
    }
    private string path(T keyEntity) {
        return schema.setName ~ formatEntityKey(schema, encodeEntity(keyEntity));
    }
    TypedEntity!T get(T keyEntity) {
        return decodeTypedEntity!T(client.get(path(keyEntity)));
    }
    TypedEntity!T create(T value) {
        return decodeTypedEntity!T(parseJSON(client.create(schema.setName, encodeEntity(value))));
    }
    void patch(T keyEntity, JSONValue changes, string etag) {
        enforce(etag.length, "If-Match required");
        client.update(path(keyEntity), changes, etag);
    }
    void remove(T keyEntity, string etag) {
        enforce(etag.length, "If-Match required");
        client.remove(path(keyEntity), etag);
    }
}
TypedEntitySet!T entitySet(T)(ODataClient client, string setName = "") {
    return TypedEntitySet!T(client, setName);
}
unittest {
    @ODataEntity("Products") struct Product {
        @ODataProperty("ID") @ODataKey() int id;
        @ODataProperty("Name") string name;
        @ODataProperty("Active") bool active;
        @ODataProperty("Price") double price;
        string internal;
    }
    auto row = parseJSON(`{"ID":7,"Name":"A","Active":true,"Price":12.5,"@odata.etag":"tag","internal":"ignore"}`);
    auto decoded = decodeTypedEntity!Product(row);
    assert(decoded.value.id == 7 && decoded.value.active && decoded.value.price == 12.5);
    assert(decoded.value.internal.length == 0 && decoded.etag == "tag");
    assertThrown(decodeEntity!Product(parseJSON(`{"ID":7}`)));
    row.object["ID"] = JSONValue(2147483648L);
    assertThrown(decodeEntity!Product(row));
    row.object["ID"] = JSONValue(null);
    assertThrown(decodeEntity!Product(row));
    auto page = decodeTypedPage!Product(Page.parse(`{"value":[{"ID":1,"Name":"A","Active":false,"Price":3}],"@odata.count":2,"@odata.nextLink":"next"}`));
    assert(page.count == 2 && page.nextLink == "next" && page.values[0].value.price == 3);
    auto client = new ODataClient("http://localhost:8080/odata");
    auto original = client.entitySet!Product();
    auto filtered = original.filter("ID gt 0").top(5).count();
    assert(original.query.top == -1 && filtered.query.top == 5 && filtered.query.count);
    assert(filtered.path(Product(7,"",false,0)) == "Products(7)");
    auto searched = original.search("new item").customOption("lang", "de");
    auto alternate = searched.customOption("lang", "en").customOption("mode", "fast");
    assert(original.query.encode() == "");
    assert(searched.query.encode() == "?$search=new%20item&lang=de");
    assert(alternate.query.encode() == "?$search=new%20item&lang=en&mode=fast");
    assertThrown(original.customOption("$top", "1"));
}
