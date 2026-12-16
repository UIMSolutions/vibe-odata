module vibe.odata.transaction.memory;
import vibe.odata.transaction.core;
import vibe.odata.entity.store;
import vibe.odata.edm.model;
import vibe.odata.core : ODataError;
import std.json;
import std.exception : enforce, assertThrown;

// Single-threaded optimistic reference provider. All mutations must use
// transaction-local handles. No durability or cross-thread synchronization.
final class TransactionalMemoryStore : TransactionProvider {
    private MemoryEntityStore committed;
    private ulong generation;
    this(EdmEntity schema) { committed = new MemoryEntityStore(schema); }
    JSONValue[] list() { return committed.list(); }
    StoredEntity get(JSONValue key) { return committed.get(key); }
    Transaction begin() { return beginEntity(); }
    MemoryEntityTransaction beginEntity() {
        return new MemoryEntityTransaction(this, committed.snapshot(), generation);
    }
}
final class MemoryEntityTransaction : Transaction, EntityStore {
    private TransactionalMemoryStore owner;
    private MemoryEntityStore working;
    private ulong baseGeneration;
    private bool closed;
    private this(TransactionalMemoryStore owner, MemoryEntityStore working, ulong generation) {
        this.owner = owner; this.working = working; baseGeneration = generation;
    }
    private void checkOpen() { enforce(!closed, "Transaction already closed"); }
    JSONValue[] list() { checkOpen(); return working.list(); }
    StoredEntity get(JSONValue key) { checkOpen(); return working.get(key); }
    StoredEntity create(JSONValue payload) { checkOpen(); return working.create(payload); }
    StoredEntity replace(JSONValue key, JSONValue payload, string tag) {
        checkOpen(); return working.replace(key,payload,tag);
    }
    StoredEntity patch(JSONValue key, JSONValue delta, string tag) {
        checkOpen(); return working.patch(key,delta,tag);
    }
    void remove(JSONValue key, string tag) { checkOpen(); working.remove(key,tag); }
    void commit() {
        checkOpen();
        if (owner.generation != baseGeneration) throw new ODataError(409,"Transaction conflict");
        enforce(owner.generation < ulong.max, "Transaction generation exhausted");
        owner.committed = working;
        ++owner.generation;
        closed = true; working = null;
    }
    void rollback() {
        if (closed) return;
        closed = true; working = null;
    }
}
unittest {
    auto schema = EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true),EdmProperty("Name","Edm.String")]);
    auto store = new TransactionalMemoryStore(schema);
    auto key = parseJSON(`{"ID":1}`);
    auto tx = store.beginEntity();
    auto row = tx.create(parseJSON(`{"ID":1,"Name":"A"}`));
    assert(store.list().length == 0 && tx.list().length == 1);
    tx.commit();
    assert(store.get(key).etag == row.etag);
    assertThrown(tx.list());
    auto a = store.beginEntity();
    auto b = store.beginEntity();
    auto updated = a.patch(key,parseJSON(`{"Name":"B"}`),row.etag);
    assert(b.get(key).etag == row.etag);
    a.commit();
    assertThrown!ODataError(b.commit());
    b.rollback();
    assert(store.get(key).etag == updated.etag);
    assertThrown(inTransaction(store,(Transaction t) {
        auto local = cast(MemoryEntityTransaction)t;
        local.remove(key,updated.etag);
        local.create(parseJSON(`{"ID":2,"Name":"C"}`));
        throw new Exception("rollback");
    }));
    assert(store.list().length == 1 && store.get(key).etag == updated.etag);
    inTransaction(store,(Transaction t) {
        auto local = cast(MemoryEntityTransaction)t;
        local.remove(key,updated.etag);
        local.create(parseJSON(`{"ID":2,"Name":"C"}`));
    });
    assert(store.list().length == 1 && store.list()[0]["ID"].integer == 2);
}
