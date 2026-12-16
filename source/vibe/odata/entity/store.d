module vibe.odata.entity.store;
import vibe.odata.edm.model;
import vibe.odata.server : EntityProvider;
import vibe.odata.core : ODataError;
import std.json;
import std.exception : enforce;
import std.conv : to;
import std.uuid : randomUUID;
import std.math : isFinite;
import std.utf : byDchar;
import std.range : walkLength;

struct StoredEntity {
    JSONValue payload;
    string etag;
}
interface EntityStore : EntityProvider {
    StoredEntity get(JSONValue key);
    StoredEntity create(JSONValue payload);
    StoredEntity replace(JSONValue key, JSONValue payload, string ifMatch);
    StoredEntity patch(JSONValue key, JSONValue changes, string ifMatch);
    void remove(JSONValue key, string ifMatch);
}
private void require(bool condition, int status, string message) {
    if (!condition) throw new ODataError(status, message);
}
private JSONValue cloneValue(JSONValue value) {
    return parseJSON(value.toString());
}
private bool validValue(const JSONValue v, EdmProperty p) {
    if (v.type == JSONType.null_) return p.nullable;
    switch (p.type) {
        case "Edm.String":
            return v.type == JSONType.string &&
                (p.maxLength < 0 || v.str.byDchar.walkLength <= cast(size_t)p.maxLength);
        case "Edm.Boolean":
            return v.type == JSONType.true_ || v.type == JSONType.false_;
        case "Edm.Single": case "Edm.Double":
            if (v.type == JSONType.integer) return true;
            if (v.type != JSONType.float_) return false;
            return isFinite(v.floating) && (p.type != "Edm.Single" ||
                (v.floating >= -float.max && v.floating <= float.max));
        default:
            if (v.type != JSONType.integer) return false;
            auto n = v.integer;
            switch (p.type) {
                case "Edm.Byte": return n >= 0 && n <= 255;
                case "Edm.SByte": return n >= -128 && n <= 127;
                case "Edm.Int16": return n >= short.min && n <= short.max;
                case "Edm.Int32": return n >= int.min && n <= int.max;
                case "Edm.Int64": return true;
                default: return false;
            }
    }
}
// Reference provider for a single execution thread; not a shared or
// persistent store. Calls never yield. Payloads returned are detached copies.
final class MemoryEntityStore : EntityStore {
    private EdmEntity entity;
    private EdmProperty[string] properties;
    private StoredEntity[string] rows;
    this(EdmEntity entity) {
        EdmModel m; m.entities ~= entity; m.validate();
        this.entity = entity;
        this.entity.properties = entity.properties.dup;
        foreach (p; this.entity.properties) properties[p.name] = p;
    }
    // Detached snapshot preserving ETags; used by transactional reference provider.
    MemoryEntityStore snapshot() {
        auto copy = new MemoryEntityStore(entity);
        foreach (key, row; rows) copy.rows[key] = detached(row);
        return copy;
    }
    private string canonicalKey(JSONValue key, bool exact) {
        require(key.type == JSONType.object, 400, "Expected key object");
        JSONValue[] parts;
        foreach (p; entity.properties) if (p.key) {
            auto v = p.name in key.object;
            require(v !is null && validValue(*v,p),400,"Missing or invalid key");
            parts ~= *v;
        }
        require(!exact || key.object.length == parts.length,400,"Unexpected key property");
        return JSONValue(parts).toString();
    }
    private JSONValue normalized(JSONValue payload, bool complete) {
        require(payload.type == JSONType.object,400,"Expected entity object");
        JSONValue[string] obj;
        foreach (name,v; payload.object) {
            auto p = name in properties;
            require(p !is null && validValue(v,*p),400,"Unknown or invalid property");
            obj[name] = v;
        }
        if (complete) foreach (p; entity.properties) {
            if (!(p.name in obj)) {
                require(p.nullable,400,"Missing required property");
                obj[p.name] = JSONValue(null);
            }
        }
        return cloneValue(JSONValue(obj));
    }
    private StoredEntity detached(StoredEntity row) {
        return StoredEntity(cloneValue(row.payload),row.etag);
    }
    private StoredEntity* existing(string key) {
        auto row = key in rows;
        require(row !is null,404,"Entity not found");
        return row;
    }
    private void checkTag(string actual,string supplied) {
        require(supplied.length != 0,428,"If-Match required");
        require(supplied == "*" || supplied == actual,412,"ETag mismatch");
    }
    private StoredEntity fresh(JSONValue value) {
        return StoredEntity(value,"\"" ~ randomUUID().toString() ~ "\"");
    }
    JSONValue[] list() {
        import std.algorithm : sort;
        auto keys = rows.keys;
        keys.sort();
        JSONValue[] result;
        foreach (key; keys) result ~= cloneValue(rows[key].payload);
        return result;
    }
    StoredEntity get(JSONValue key) {
        return detached(*existing(canonicalKey(key,true)));
    }
    StoredEntity create(JSONValue payload) {
        auto value = normalized(payload,true);
        auto key = canonicalKey(value,false);
        require(!(key in rows),409,"Duplicate key");
        auto row = fresh(value);
        rows[key] = row;
        return detached(row);
    }
    StoredEntity replace(JSONValue key,JSONValue payload,string ifMatch) {
        auto id = canonicalKey(key,true);
        auto old = existing(id);
        checkTag(old.etag,ifMatch);
        auto value = normalized(payload,true);
        require(canonicalKey(value,false) == id,400,"Key cannot change");
        auto row = fresh(value);
        rows[id] = row;
        return detached(row);
    }
    StoredEntity patch(JSONValue key,JSONValue changes,string ifMatch) {
        auto id = canonicalKey(key,true);
        auto old = existing(id);
        checkTag(old.etag,ifMatch);
        auto delta = normalized(changes,false);
        auto value = cloneValue(old.payload);
        foreach (name,v; delta.object) {
            require(!properties[name].key,400,"Key cannot be patched");
            value.object[name] = v;
        }
        auto row = fresh(normalized(value,true));
        rows[id] = row;
        return detached(row);
    }
    void remove(JSONValue key,string ifMatch) {
        auto id = canonicalKey(key,true);
        checkTag(existing(id).etag,ifMatch);
        rows.remove(id);
    }
}
unittest {
    import std.exception : assertThrown;
    EdmEntity e = EdmEntity("Product","Products",[
        EdmProperty("ID","Edm.Int32",true),
        EdmProperty("Site","Edm.String",true),
        EdmProperty("Name","Edm.String",false,false,20),
        EdmProperty("Note","Edm.String",false,true)]);
    auto store = new MemoryEntityStore(e);
    auto key = parseJSON(`{"Site":"A","ID":1}`);
    auto a = store.create(parseJSON(`{"ID":1,"Site":"A","Name":"First"}`));
    assert(a.payload["Note"].type == JSONType.null_);
    assert(store.get(key).etag == a.etag);
    a.payload.object["Name"] = JSONValue("tampered");
    assert(store.get(key).payload["Name"].str == "First");
    assertThrown!ODataError(store.create(a.payload));
    assertThrown!ODataError(store.patch(key,parseJSON(`{"Name":"New"}`),""));
    auto b = store.patch(key,parseJSON(`{"Name":"New"}`),a.etag);
    assert(b.etag != a.etag && b.payload["Name"].str == "New");
    assertThrown!ODataError(store.remove(key,a.etag));
    assertThrown!ODataError(store.patch(key,parseJSON(`{"ID":2}`),b.etag));
    assertThrown!ODataError(store.patch(key,parseJSON(`{"Secret":1}`),b.etag));
    assertThrown!ODataError(store.replace(key,parseJSON(`{"ID":2,"Site":"A","Name":"New"}`),b.etag));
    assert(store.list().length == 1 && store.get(key).etag == b.etag);
    store.remove(key,b.etag);
    assertThrown!ODataError(store.get(key));
}
