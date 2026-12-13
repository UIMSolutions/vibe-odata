module vibe.odata.client;
import vibe.odata.core;
import vibe.http.client;
import vibe.http.common : HTTPMethod;
import vibe.stream.operations : readAllUTF8;
import std.json;
import std.string : stripRight;

class ODataClient {
    private string root;
    private string authorization;
    this(string serviceRoot, string authorization = "") {
        root = serviceRoot;
        while (root.length && root[$-1] == '/') root = root[0..$-1];
        this.authorization = authorization;
    }
    string request(HTTPMethod method, string path, string body = "", string etag = "") {
        string result;
        requestHTTP(root ~ "/" ~ path,
            (scope HTTPClientRequest req) {
                req.method = method;
                req.headers["Accept"] = "application/json";
                req.headers["OData-Version"] = "4.0";
                if (authorization.length) req.headers["Authorization"] = authorization;
                if (etag.length) req.headers["If-Match"] = etag;
                if (body.length) req.writeBody(cast(const(ubyte)[])body, "application/json");
            },
            (scope HTTPClientResponse res) {
                result = res.bodyReader.readAllUTF8();
                if (res.statusCode < 200 || res.statusCode >= 300) throw new ODataError(res.statusCode, result);
            });
        return result;
    }
    JSONValue discover() { return parseJSON(request(HTTPMethod.GET, "")); }
    string metadata() { return request(HTTPMethod.GET, "$metadata"); }
    Page list(string set, Query q = Query.init) { requireIdentifier(set); return Page.parse(request(HTTPMethod.GET, set ~ q.encode())); }
    JSONValue get(string entityPath) { return parseJSON(request(HTTPMethod.GET, entityPath)); }
    string create(string set, JSONValue value) { requireIdentifier(set); return request(HTTPMethod.POST, set, value.toString()); }
    void update(string entityPath, JSONValue value, string etag = "") { request(HTTPMethod.PATCH, entityPath, value.toString(), etag); }
    void remove(string entityPath, string etag = "") { request(HTTPMethod.DELETE, entityPath, "", etag); }
}
