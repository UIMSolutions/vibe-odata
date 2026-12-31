module vibe.odata.transaction.container;
import vibe.odata.transaction.core;
import vibe.odata.entity.store;
import vibe.odata.edm.model;
import vibe.odata.core : ODataError;
import std.json;
import std.exception : enforce, assertThrown;

// One provider owns all sets and publishes a single snapshot on commit.
// Single execution thread; no durable storage or cross-thread synchronization.
final class TransactionalMemoryContainer : TransactionProvider {
    private MemoryEntityStore[string] committed;
    private ulong generation;
    this(EdmModel model) {
        model.validate();
        foreach (schema; model.entities)
            committed[schema.setName] = new MemoryEntityStore(schema);
    }
    private MemoryEntityStore lookup(string name) {
        auto p = name in committed;
        if (p is null) throw new ODataError(404,"Unknown entity set");
        return *p;
    }
    JSONValue[] list(string name) { return lookup(name).list(); }
    StoredEntity get(string name, JSONValue key) { return lookup(name).get(key); }
    Transaction begin() { return beginEntities(); }
    MemoryContainerTransaction beginEntities() {
        MemoryEntityStore[string] working;
        foreach (name, store; committed) working[name] = store.snapshot();
        return new MemoryContainerTransaction(this,working,generation);
    }
}
final class MemoryContainerTransaction : Transaction {
    private TransactionalMemoryContainer owner;
    private MemoryEntityStore[string] working;
    private ulong baseGeneration;
    private bool closed;
    private this(TransactionalMemoryContainer owner, MemoryEntityStore[string] working, ulong generation) {
        this.owner = owner; this.working = working; baseGeneration = generation;
    }
    private void checkOpen() { enforce(!closed,"Transaction already closed"); }
    private MemoryEntityStore lookup(string name) {
        checkOpen();
        auto p = name in working;
        if (p is null) throw new ODataError(404,"Unknown entity set");
        return *p;
    }
    // Return a guarded facade, never the underlying mutable snapshot.
    EntityStore entities(string name) {
        lookup(name);
        return new TransactionSet(this,name);
    }
    void commit() {
        checkOpen();
        if (owner.generation != baseGeneration) throw new ODataError(409,"Transaction conflict");
        enforce(owner.generation < ulong.max,"Transaction generation exhausted");
        owner.committed = working;
        ++owner.generation;
        closed = true; working = null;
    }
    void rollback() {
        if (closed) return;
        closed = true; working = null;
    }
}
private final class TransactionSet : EntityStore {
    private MemoryContainerTransaction tx;
    private string name;
    this(MemoryContainerTransaction tx,string name) { this.tx = tx; this.name = name; }
    JSONValue[] list() { return tx.lookup(name).list(); }
    StoredEntity get(JSONValue key) { return tx.lookup(name).get(key); }
    StoredEntity create(JSONValue payload) { return tx.lookup(name).create(payload); }
    StoredEntity replace(JSONValue key,JSONValue payload,string tag) { return tx.lookup(name).replace(key,payload,tag); }
    StoredEntity patch(JSONValue key,JSONValue changes,string tag) { return tx.lookup(name).patch(key,changes,tag); }
    void remove(JSONValue key,string tag) { tx.lookup(name).remove(key,tag); }
}
unittest {
    EdmModel model;
    model.entities = [
        EdmEntity("Order","Orders",[EdmProperty("ID","Edm.Int32",true)]),
        EdmEntity("Item","Items",[EdmProperty("ID","Edm.Int32",true),EdmProperty("OrderID","Edm.Int32")])];
    auto db = new TransactionalMemoryContainer(model);
    auto key = parseJSON(`{"ID":1}`);
    auto tx = db.beginEntities();
    auto orders = tx.entities("Orders");
    auto row = orders.create(key);
    tx.entities("Items").create(parseJSON(`{"ID":1,"OrderID":1}`));
    assert(db.list("Orders").length == 0 && db.list("Items").length == 0);
    tx.commit();
    assert(db.get("Orders",key).etag == row.etag && db.list("Items").length == 1);
    assertThrown(orders.create(parseJSON(`{"ID":2}`)));
    assertThrown(tx.entities("Orders"));
    assertThrown(inTransaction(db,(Transaction t) {
        auto local = cast(MemoryContainerTransaction)t;
        local.entities("Orders").remove(key,row.etag);
        local.entities("Items").create(parseJSON(`{"ID":1,"OrderID":1}`));
    }));
    assert(db.get("Orders",key).etag == row.etag && db.list("Items").length == 1);
    auto a = db.beginEntities(), b = db.beginEntities();
    a.entities("Orders").create(parseJSON(`{"ID":2}`));
    b.entities("Items").create(parseJSON(`{"ID":2,"OrderID":1}`));
    a.commit();
    assertThrown!ODataError(b.commit());
    b.rollback();
    assert(db.list("Orders").length == 2 && db.list("Items").length == 1);
    assertThrown!ODataError(db.list("Unknown"));
    auto c = db.beginEntities();
    auto handle = c.entities("Items");
    c.rollback();
    assertThrown(handle.list());
}
