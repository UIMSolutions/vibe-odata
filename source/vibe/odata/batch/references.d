module vibe.odata.batch.references;
import vibe.odata.batch.request;
import vibe.odata.batch.multipart;
import vibe.odata.batch.changeset;
import vibe.odata.batch.crud;
import vibe.odata.transaction.core;
import vibe.odata.transaction.container;
import vibe.odata.edm.model;
import vibe.odata.entity.key;
import vibe.odata.core : ODataError;
import std.exception : enforce, assertThrown;
import std.json;

// Resolve exact $Content-ID targets of earlier successful creates only.
// Never retain provisional references outside this transaction.
ChangeSetResult executeReferencedChangeSet(TransactionProvider provider, MimePart part,
    EdmModel model, TransactionStoreResolver stores) {
    enforce(provider !is null && stores !is null, "Missing transaction adapter");
    model.validate();
    enforce(part.children.length && part.children.length <= 100, "Invalid changeset size");
    bool[string] ids;
    foreach (child; part.children) {
        auto id = child.headers.get("content-id","");
        enforce(id.length && id.length <= 64 && !(id in ids),"Invalid or duplicate Content-ID");
        foreach (c; id) enforce((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') ||
            (c >= 'a' && c <= 'z') || c == '_',"Unsupported Content-ID");
        ids[id] = true;
    }
    ChangeResult[] pending;
    string[string] references;
    string failedId;
    ODataError rejection;
    auto handler = crudChangeHandler(stores);
    try {
        inTransaction(provider,(Transaction tx) {
            foreach (child; part.children) {
                auto id = child.headers["content-id"];
                try {
                    ChangeOperation op;
                    try {
                        op = parseChangeRequestResolved(child,model,(string reference) {
                            auto target = reference in references;
                            enforce(target !is null,"Unknown or forward Content-ID");
                            return *target;
                        });
                    } catch (Exception e) {
                        throw new ODataError(400,"Invalid changeset request or reference");
                    }
                    auto result = handler(tx,op);
                    if (result.status < 200 || result.status >= 300)
                        throw new ODataError(500,"Unexpected change result");
                    if (op.method == ChangeMethod.create) {
                        foreach (schema; model.entities) if (schema.setName == op.entitySet) {
                            references[id] = schema.setName ~ formatEntityKey(schema,result.payload);
                            break;
                        }
                    }
                    pending ~= result;
                } catch (ODataError e) {
                    failedId = "id_" ~ id;
                    rejection = e;
                    throw e;
                }
            }
        });
    } catch (ODataError e) {
        if (rejection is null || e !is rejection) throw e;
        return ChangeSetResult(false,[],failedId,e.status >= 400 && e.status <= 599 ? e.status : 500);
    }
    return ChangeSetResult(true,pending,"",0);
}
ChangeSetResult executeReferencedChangeSet(TransactionalMemoryContainer container, MimePart part, EdmModel model) {
    return executeReferencedChangeSet(container,part,model,(Transaction tx,string name) {
        auto local = cast(MemoryContainerTransaction)tx;
        enforce(local !is null,"Unexpected transaction implementation");
        return local.entities(name);
    });
}
unittest {
    import std.json;
    EdmModel model;
    model.entities = [EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true),EdmProperty("Name","Edm.String")])];
    auto db = new TransactionalMemoryContainer(model);
    MimePart a,b,group;
    a.headers = ["content-type":"application/http","content-id":"1"];
    a.body = "POST Products HTTP/1.1\r\nContent-Type: application/json\r\n\r\n{\"ID\":1,\"Name\":\"A\"}";
    b.headers = ["content-type":"application/http","content-id":"2"];
    b.body = "PATCH $1 HTTP/1.1\r\nContent-Type: application/json\r\nIf-Match: *\r\n\r\n{\"Name\":\"B\"}";
    group.children = [a,b];
    auto result = executeReferencedChangeSet(db,group,model);
    assert(result.committed && result.results.length == 2);
    assert(db.get("Products",parseJSON(`{"ID":1}`)).payload["Name"].str == "B");
    a.body = "POST Products HTTP/1.1\r\nContent-Type: application/json\r\n\r\n{\"ID\":2,\"Name\":\"C\"}";
    b.body = "DELETE $3 HTTP/1.1\r\nIf-Match: *\r\n\r\n";
    group.children = [a,b];
    result = executeReferencedChangeSet(db,group,model);
    assert(!result.committed && result.failedId == "id_2" && result.failureStatus == 400 && !result.results.length);
    assert(db.list("Products").length == 1);
    group.children = [a,a];
    assertThrown(executeReferencedChangeSet(db,group,model));
}
