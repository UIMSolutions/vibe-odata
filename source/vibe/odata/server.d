module vibe.odata.server;
import vibe.odata.core;
import vibe.odata.edm.model;
import vibe.odata.csdl.generator;
import vibe.odata.query.plan;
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
    this(string publicRoot, EdmModel model) {
        this(publicRoot, generateCsdl(model));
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
    void add(string name, EntityProvider provider) { requireIdentifier(name); enforce(provider !is null); providers[name] = provider; }
    void mount(URLRouter router, string prefix) {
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
