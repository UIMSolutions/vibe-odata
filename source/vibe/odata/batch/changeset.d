module vibe.odata.batch.changeset;
import vibe.odata.transaction.core;
import vibe.odata.core : ODataError, requireIdentifier;
import std.json;
import std.exception : enforce, assertThrown;

enum ChangeMethod { create, replace, patch, remove }
struct ChangeOperation {
    string id;
    ChangeMethod method;
    string entitySet;
    JSONValue key;
    JSONValue payload;
    string ifMatch;
}
struct ChangeResult {
    string id;
    int status;
    JSONValue payload;
    string etag;
}
struct ChangeSetResult {
    bool committed;
    ChangeResult[] results;
    string failedId;
    int failureStatus;
}
// Adapter must use only enlisted resources and perform no external effects.
alias ChangeHandler = ChangeResult delegate(Transaction, ChangeOperation);

// Results are not published until commit. A failed operation discards all
// provisional successes. Commit/rollback failures propagate as exceptions,
// since the outcome of an arbitrary provider may be ambiguous.
ChangeSetResult executeChangeSet(TransactionProvider provider, ChangeOperation[] operations, ChangeHandler handler) {
    enforce(provider !is null && handler !is null, "Missing changeset adapter");
    enforce(operations.length > 0 && operations.length <= 100, "Invalid changeset size");
    bool[string] seen;
    foreach (op; operations) {
        requireIdentifier(op.id);
        requireIdentifier(op.entitySet);
        enforce(!(op.id in seen), "Duplicate operation ID");
        enforce(op.method >= ChangeMethod.create && op.method <= ChangeMethod.remove, "Invalid method");
        seen[op.id] = true;
    }
    ChangeResult[] pending;
    string failedId;
    ODataError rejected;
    try {
        inTransaction(provider,(Transaction tx) {
            foreach (op; operations) {
                try {
                    auto result = handler(tx,op);
                    if (result.status < 200 || result.status >= 300)
                        throw new ODataError(result.status >= 400 && result.status <= 599 ? result.status : 500,"Change rejected");
                    result.id = op.id;
                    pending ~= result;
                } catch (ODataError e) {
                    failedId = op.id;
                    rejected = e;
                    throw e;
                }
            }
        });
    } catch (ODataError e) {
        if (rejected is null || e !is rejected) throw e;
        return ChangeSetResult(false,[],failedId,e.status >= 400 && e.status <= 599 ? e.status : 500);
    }
    return ChangeSetResult(true,pending,"",0);
}

unittest {
    import vibe.odata.transaction.container;
    import vibe.odata.edm.model;
    import vibe.odata.entity.store;
    EdmModel model;
    model.entities = [
        EdmEntity("Order","Orders",[EdmProperty("ID","Edm.Int32",true)]),
        EdmEntity("Item","Items",[EdmProperty("ID","Edm.Int32",true)])];
    auto db = new TransactionalMemoryContainer(model);
    ChangeHandler handler = (Transaction t, ChangeOperation op) {
        auto store = (cast(MemoryContainerTransaction)t).entities(op.entitySet);
        auto row = store.create(op.payload);
        return ChangeResult(op.id,201,row.payload,row.etag);
    };
    ChangeOperation a = ChangeOperation("a",ChangeMethod.create,"Orders",JSONValue(null),parseJSON(`{"ID":1}`));
    ChangeOperation b = ChangeOperation("b",ChangeMethod.create,"Items",JSONValue(null),parseJSON(`{"ID":1}`));
    auto ok = executeChangeSet(db,[a,b],handler);
    assert(ok.committed && ok.results.length == 2 && ok.results[0].etag.length);
    a.payload = parseJSON(`{"ID":2}`);
    auto bad = executeChangeSet(db,[a,b],handler);
    assert(!bad.committed && bad.results.length == 0 && bad.failedId == "b" && bad.failureStatus == 409);
    assert(db.list("Orders").length == 1 && db.list("Items").length == 1);
    assertThrown(executeChangeSet(db,[a,a],handler));
    assertThrown(executeChangeSet(db,[],handler));
}
