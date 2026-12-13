module vibe.odata.server;
import vibe.odata.core;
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
        foreach (name, provider; providers) mountSet(router, prefix, name, provider);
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
