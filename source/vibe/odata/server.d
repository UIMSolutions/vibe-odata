module vibe.odata.server;
import vibe.odata.core;
import vibe.odata.edm.model;
import vibe.odata.csdl.generator;
import vibe.odata.query.plan;
import vibe.odata.operation.registry;
import vibe.odata.operation.http;
import vibe.odata.entity.store : EntityStore, StoredEntity;
import vibe.odata.entity.key;
import vibe.stream.operations : readAllUTF8;
import vibe.http.common : HTTPMethod;
import vibe.http.router;
import vibe.http.server;
import std.json;
import std.conv : to, ConvException;
import std.algorithm : min;
import std.exception : enforce;

interface EntityProvider {
    JSONValue[] list();
}
class ODataService {
    private string root, metadataXml;
    private EntityProvider[string] providers;
    private EdmEntity[string] schemas;
    private EntityStore[string] stores;
    private EdmModel operationModel;
    private bool hasModel, mounted;
    private OperationRegistry operations;
    this(string publicRoot, EdmModel model) {
        this(publicRoot, generateCsdl(model));
        hasModel = true;
        operationModel = model;
        operationModel.entities = model.entities.dup;
        foreach (ref entity; operationModel.entities) entity.properties = entity.properties.dup;
        operations = new OperationRegistry;
        foreach (entity; model.entities) {
            auto copy = entity;
            copy.properties = entity.properties.dup;
            schemas[entity.setName] = copy;
        }
    }
    this(string publicRoot, string metadataXml) {
        enforce(publicRoot.length && publicRoot[$-1] == '/', "Root must end with /");
        root = publicRoot; this.metadataXml = metadataXml;
    }
    void add(string name, EntityProvider provider) { enforce(!mounted, "Already mounted"); requireIdentifier(name); enforce(provider !is null); providers[name] = provider; }
    void addStore(string name, EntityStore store) {
        enforce(name in schemas, "Store requires an EDM entity set");
        add(name, store);
        stores[name] = store;
    }
    void addOperation(OperationDefinition definition, OperationHandler handler) {
        enforce(hasModel && !mounted, "Operations require an unmounted EDM service");
        operations.add(definition, handler);
    }
    void mount(URLRouter router, string prefix) {
        enforce(!mounted, "Already mounted");
        if (hasModel) {
            auto definitions = operations.definitions();
            foreach (def; definitions) foreach (name, provider; providers) {
                import std.string : startsWith;
                enforce(!def.name.startsWith(name) && !name.startsWith(def.name), "Overlapping operation and entity routes");
            }
            foreach (a; definitions) foreach (b; definitions) {
                import std.string : startsWith;
                enforce(a.name == b.name || !a.name.startsWith(b.name), "Overlapping operation routes");
            }
            metadataXml = generateCsdl(operationModel, definitions);
            foreach (def; definitions) mountOperation(router, prefix, root, operations, def);
        }
        mounted = true;
        router.get(prefix ~ "/", (scope HTTPServerRequest req, scope HTTPServerResponse res) {
            JSONValue[] entries;
            foreach (name, provider; providers) entries ~= JSONValue(["name":name, "kind":"EntitySet", "url":name]);
            JSONValue[string] doc = ["@odata.context":JSONValue(root ~ "$metadata"), "value":JSONValue(entries)];
            reply(res, JSONValue(doc));
        });
        router.get(prefix ~ "/$metadata", (scope HTTPServerRequest req, scope HTTPServerResponse res) {
            res.headers["OData-Version"] = "4.0";
            res.writeBody(metadataXml, "application/xml");
        });
        foreach (name, provider; providers) {
            if (auto entity = name in schemas) mountQuerySet(router, prefix, name, provider, *entity);
            else mountSet(router, prefix, name, provider);
            if (auto store = name in stores) mountCrud(router, prefix, name, *store, schemas[name]);
        }
    }
    private void mountCrud(URLRouter router, string prefix, string name, EntityStore store, EdmEntity entity) {
        auto collection = prefix ~ "/" ~ name;
        // vibe.d partial-segment placeholder; suffix is URL-decoded by router.
        auto item = collection ~ ":odataKey";
        router.post(collection, (scope HTTPServerRequest req, scope HTTPServerResponse res) {
            crud(req,res,name,entity,store,true);
        });
        foreach (method; [HTTPMethod.GET, HTTPMethod.PUT, HTTPMethod.PATCH, HTTPMethod.DELETE]) {
            router.match(method,item,(scope HTTPServerRequest req, scope HTTPServerResponse res) {
                crud(req,res,name,entity,store,false);
            });
        }
    }
    private void crud(scope HTTPServerRequest req, scope HTTPServerResponse res, string name,
                      EdmEntity entity, EntityStore store, bool collection) {
        JSONValue key;
        JSONValue payload;
        string tag;
        try {
            if (!collection) key = parseEntityKey(req.params["odataKey"],entity);
            if (req.method == HTTPMethod.POST || req.method == HTTPMethod.PUT || req.method == HTTPMethod.PATCH) {
                import std.string : startsWith;
                auto contentType = req.headers.get("Content-Type","");
                if (!(contentType == "application/json" || contentType.startsWith("application/json;"))) {
                    error(res,415,"UnsupportedMediaType","Expected application/json"); return;
                }
                // Require a bounded explicit length for this experimental write endpoint.
                auto length = req.headers.get("Content-Length","").to!size_t;
                if (length > 1024*1024) { error(res,413,"PayloadTooLarge","Maximum body size is 1 MiB"); return; }
                auto body = req.bodyReader.readAllUTF8();
                enforce(body.length == length && body.length <= 1024*1024, "Invalid body length");
                payload = parseJSON(body);
            }
            tag = req.headers.get("If-Match","");
        } catch (Exception e) {
            error(res,400,"InvalidRequest","Invalid key or payload"); return;
        }
        try {
            StoredEntity row;
            final switch (crudOperation(req.method)) {
                case CrudOperation.read: row = store.get(key); break;
                case CrudOperation.create:
                    row = store.create(payload);
                    res.statusCode = 201;
                    res.headers["Location"] = root ~ name ~ formatEntityKey(entity,row.payload);
                    break;
                case CrudOperation.replace: row = store.replace(key,payload,tag); break;
                case CrudOperation.patch: row = store.patch(key,payload,tag); break;
                case CrudOperation.remove:
                    store.remove(key,tag);
                    res.statusCode = 204;
                    res.headers["OData-Version"] = "4.0";
                    res.writeVoidBody();
                    return;
            }
            auto doc = row.payload;
            doc.object["@odata.context"] = JSONValue(root ~ "$metadata#" ~ name ~ "/$entity");
            doc.object["@odata.etag"] = JSONValue(row.etag);
            res.headers["ETag"] = row.etag;
            reply(res,doc);
        } catch (ODataError e) {
            error(res,e.status,"EntityError","Entity operation rejected");
        } catch (Exception e) {
            error(res,500,"ProviderError","Unable to execute entity operation");
        }
    }
    private void mountQuerySet(URLRouter router, string prefix, string name, EntityProvider provider, EdmEntity entity) {
        router.get(prefix ~ "/" ~ name, (scope HTTPServerRequest req, scope HTTPServerResponse res) {
            Query q;
            QueryPlan plan;
            try {
                foreach (key; ["$expand", "$search", "$apply", "$format", "$skiptoken", "$compute"]) {
                    if (key in req.query) { error(res, 501, "NotSupported", "Unsupported query option"); return; }
                }
                if (auto v = "$filter" in req.query) { enforce((*v).length > 0); q.filter = *v; }
                if (auto v = "$select" in req.query) { enforce((*v).length > 0); q.select = *v; }
                if (auto v = "$orderby" in req.query) { enforce((*v).length > 0); q.orderby = *v; }
                if (auto v = "$top" in req.query) { q.top = (*v).to!int; enforce(q.top >= 0); }
                if (auto v = "$skip" in req.query) { q.skip = (*v).to!int; enforce(q.skip >= 0); }
                if (auto v = "$count" in req.query) {
                    enforce(*v == "true" || *v == "false");
                    q.count = *v == "true";
                }
                plan = buildQueryPlan(q, entity);
            } catch (Exception e) {
                error(res, 400, "InvalidQuery", "Invalid or unsupported query expression"); return;
            }
            JSONValue document;
            try {
                // Use the same snapshot for page and count. An internal count
                // also determines whether a default-sized page needs a nextLink.
                Query internalQuery = q;
                internalQuery.count = true;
                auto result = executeQuery(buildQueryPlan(internalQuery, entity), provider.list());
                document = queryDocument(root, name, q, plan, result);
            } catch (Exception e) {
                error(res, 500, "ProviderError", "Unable to execute query"); return;
            }
            reply(res, document);
        });
    }
    private void mountSet(URLRouter router, string prefix, string name, EntityProvider provider) {
        router.get(prefix ~ "/" ~ name, (scope HTTPServerRequest req, scope HTTPServerResponse res) {
            size_t top = 100, skip = 0;
            bool count;
            try {
                foreach (key; ["$filter", "$orderby", "$select", "$expand", "$search", "$apply", "$format", "$skiptoken"]) {
                    if (key in req.query) { error(res, 501, "NotSupported", key ~ " is not supported"); return; }
                }
                if (auto v = "$top" in req.query) top = (*v).to!size_t;
                if (auto v = "$skip" in req.query) skip = (*v).to!size_t;
                if (auto v = "$count" in req.query) {
                    if (*v != "true" && *v != "false") { error(res, 400, "InvalidQuery", "Invalid count"); return; }
                    count = *v == "true";
                }
            } catch (ConvException e) { error(res, 400, "InvalidQuery", "Invalid paging value"); return; }
            auto rows = provider.list();
            auto start = min(skip, rows.length);
            auto end = start + min(top, rows.length - start);
            JSONValue[string] doc = ["@odata.context":JSONValue(root ~ "$metadata#" ~ name), "value":JSONValue(rows[start..end])];
            if (count) doc["@odata.count"] = JSONValue(cast(long)rows.length);
            if (!("$top" in req.query) && end < rows.length)
                doc["@odata.nextLink"] = JSONValue(root ~ name ~ "?$skip=" ~ end.to!string ~ (count ? "&$count=true" : ""));
            reply(res, JSONValue(doc));
        });
    }
}
private void reply(scope HTTPServerResponse res, JSONValue body) {
    res.headers["OData-Version"] = "4.0";
    res.writeBody(body.toString(), "application/json;odata.metadata=minimal");
}
private void error(scope HTTPServerResponse res, int status, string code, string message) {
    res.statusCode = status;
    reply(res, JSONValue(["error":JSONValue(["code":code,"message":message])]));
}

private JSONValue queryDocument(string root, string name, Query q, const QueryPlan plan, QueryResult result) {
    auto context = root ~ "$metadata#" ~ name;
    if (q.select.length) {
        import std.string : join;
        context ~= "(" ~ plan.selection().join(",") ~ ")";
    }
    JSONValue[string] doc = ["@odata.context": JSONValue(context), "value": JSONValue(result.values)];
    if (q.count) doc["@odata.count"] = JSONValue(result.count);
    auto next = cast(long)plan.skip() + cast(long)result.values.length;
    if (q.top == -1 && result.values.length && next < result.count) {
        enforce(next <= int.max, "Paging offset exceeds supported range");
        q.skip = cast(int)next;
        doc["@odata.nextLink"] = JSONValue(root ~ name ~ q.encode());
    }
    return JSONValue(doc);
}
unittest {
    EdmEntity entity = EdmEntity("Product", "Products", [
        EdmProperty("ID", "Edm.Int32", true),
        EdmProperty("Name", "Edm.String")]);
    Query q;
    q.filter = "ID gt 0"; q.select = "Name"; q.orderby = "ID desc"; q.count = true;
    auto plan = buildQueryPlan(q, entity, 1);
    auto result = executeQuery(plan, [parseJSON(`{"ID":1,"Name":"A"}`), parseJSON(`{"ID":2,"Name":"B"}`)]);
    auto doc = queryDocument("http://localhost/odata/", "Products", q, plan, result);
    assert(doc["@odata.count"].integer == 2);
    assert(doc["value"].array[0]["Name"].str == "B");
    assert(doc["@odata.context"].str == "http://localhost/odata/$metadata#Products(Name)");
    import std.algorithm : canFind;
    auto next = doc["@odata.nextLink"].str;
    assert(next.canFind("$filter=ID%20gt%200") && next.canFind("$select=Name") &&
           next.canFind("$orderby=ID%20desc") && next.canFind("$skip=1") && next.canFind("$count=true"));
    q.top = 1;
    doc = queryDocument("http://localhost/odata/", "Products", q, buildQueryPlan(q, entity), result);
    assert(!("@odata.nextLink" in doc.object));
}

private enum CrudOperation { read, create, replace, patch, remove }
private CrudOperation crudOperation(HTTPMethod method) {
    switch (method) {
        case HTTPMethod.GET: return CrudOperation.read;
        case HTTPMethod.POST: return CrudOperation.create;
        case HTTPMethod.PUT: return CrudOperation.replace;
        case HTTPMethod.PATCH: return CrudOperation.patch;
        case HTTPMethod.DELETE: return CrudOperation.remove;
        default: throw new Exception("Unsupported method");
    }
}
