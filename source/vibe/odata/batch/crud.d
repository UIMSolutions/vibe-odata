module vibe.odata.batch.crud;
import vibe.odata.batch.changeset;
import vibe.odata.transaction.core;
import vibe.odata.transaction.container;
import vibe.odata.entity.store;
import vibe.odata.core : ODataError;
import std.json;
import std.exception : enforce, assertThrown;

// Resolve only stores enlisted in the supplied transaction. Never fall
// back to a global store, even when the requested entity set is missing.
alias TransactionStoreResolver = EntityStore delegate(Transaction, string);

ChangeHandler crudChangeHandler(TransactionStoreResolver resolver) {
    enforce(resolver !is null, "Missing transaction store resolver");
    return (Transaction tx, ChangeOperation op) {
        auto store = resolver(tx,op.entitySet);
        if (store is null) throw new ODataError(404,"Unknown entity set");
        StoredEntity row;
        final switch (op.method) {
            case ChangeMethod.create:
                if (op.key.type != JSONType.null_ || op.ifMatch.length)
                    throw new ODataError(400,"Unexpected create precondition or key");
                row = store.create(op.payload);
                return ChangeResult(op.id,201,row.payload,row.etag);
            case ChangeMethod.replace:
                row = store.replace(op.key,op.payload,op.ifMatch);
                return ChangeResult(op.id,200,row.payload,row.etag);
            case ChangeMethod.patch:
                row = store.patch(op.key,op.payload,op.ifMatch);
                return ChangeResult(op.id,200,row.payload,row.etag);
            case ChangeMethod.remove:
                if (op.payload.type != JSONType.null_)
                    throw new ODataError(400,"Unexpected delete payload");
                store.remove(op.key,op.ifMatch);
                return ChangeResult(op.id,204,JSONValue(null),"");
        }
    };
}

ChangeSetResult executeCrudChangeSet(TransactionProvider provider, ChangeOperation[] operations, TransactionStoreResolver resolver) {
    return executeChangeSet(provider,operations,crudChangeHandler(resolver));
}

ChangeSetResult executeCrudChangeSet(TransactionalMemoryContainer container, ChangeOperation[] operations) {
    enforce(container !is null,"Missing memory container");
    return executeCrudChangeSet(container,operations,(Transaction tx,string name) {
        auto local = cast(MemoryContainerTransaction)tx;
        enforce(local !is null,"Unexpected transaction implementation");
        return local.entities(name);
    });
}

unittest {
    import vibe.odata.edm.model;
    EdmModel model;
    model.entities = [
        EdmEntity("Order","Orders",[EdmProperty("ID","Edm.Int32",true),EdmProperty("Name","Edm.String")]),
        EdmEntity("Item","Items",[EdmProperty("ID","Edm.Int32",true)])];
    auto db = new TransactionalMemoryContainer(model);
    auto key = parseJSON(`{"ID":1}`);
    auto a = ChangeOperation("a",ChangeMethod.create,"Orders",JSONValue(null),parseJSON(`{"ID":1,"Name":"A"}`));
    auto b = ChangeOperation("b",ChangeMethod.create,"Items",JSONValue(null),key);
    auto result = executeCrudChangeSet(db,[a,b]);
    assert(result.committed && result.results[0].status == 201 && result.results[1].status == 201);
    auto tag = result.results[0].etag;
    auto itemTag = result.results[1].etag;
    auto patch = ChangeOperation("p",ChangeMethod.patch,"Orders",key,parseJSON(`{"Name":"B"}`),tag);
    auto remove = ChangeOperation("d",ChangeMethod.remove,"Items",key,JSONValue(null),"wrong");
    result = executeCrudChangeSet(db,[patch,remove]);
    assert(!result.committed && result.failedId == "d" && result.failureStatus == 412 && result.results.length == 0);
    assert(db.get("Orders",key).etag == tag && db.get("Orders",key).payload["Name"].str == "A");
    assert(db.get("Items",key).etag == itemTag);
    remove.ifMatch = itemTag;
    result = executeCrudChangeSet(db,[patch,remove]);
    assert(result.committed && result.results[0].status == 200 && result.results[1].status == 204);
    assert(db.list("Items").length == 0 && db.get("Orders",key).payload["Name"].str == "B");
    auto replace = ChangeOperation("r",ChangeMethod.replace,"Orders",key,parseJSON(`{"ID":1,"Name":"C"}`),result.results[0].etag);
    result = executeCrudChangeSet(db,[replace]);
    assert(result.committed && db.get("Orders",key).payload["Name"].str == "C");
    b.entitySet = "Unknown";
    result = executeCrudChangeSet(db,[b]);
    assert(!result.committed && result.failureStatus == 404);
    replace.ifMatch = "";
    result = executeCrudChangeSet(db,[replace]);
    assert(!result.committed && result.failureStatus == 428);
}
