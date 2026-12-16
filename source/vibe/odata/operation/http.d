module vibe.odata.operation.http;
import vibe.odata.operation.registry;
import vibe.odata.core : ODataError;
import vibe.http.router;
import vibe.http.server;
import vibe.stream.operations : readAllUTF8;
import std.json;
import std.exception : enforce, assertThrown;
import std.string : startsWith;
import std.conv : to;

// Restricted named scalar literal syntax, after router URL decoding.
JSONValue parseFunctionArguments(string suffix, const OperationDefinition def) {
    enforce(suffix.length >= 2 && suffix.length <= 4096 && suffix[0] == '(' && suffix[$-1] == ')', "Invalid function arguments");
    auto text = suffix[1 .. $-1];
    size_t i;
    JSONValue[string] args;
    while (i < text.length) {
        auto start = i;
        while (i < text.length && text[i] != '=' && text[i] != ',') ++i;
        enforce(i < text.length && text[i] == '=', "Expected named parameter");
        auto name = text[start .. i++];
        enforce(!(name in args), "Duplicate parameter");
        bool found;
        foreach (p; def.parameters) if (p.name == name) found = true;
        enforce(found && i < text.length, "Unknown or missing parameter");
        if (text[i] == '\'') {
            ++i;
            string value;
            bool closed;
            while (i < text.length) {
                auto c = text[i++];
                if (c == '\'') {
                    if (i < text.length && text[i] == '\'') { ++i; value ~= c; }
                    else { closed = true; break; }
                } else { enforce(c >= 32, "Invalid character"); value ~= c; }
            }
            enforce(closed, "Unterminated string");
            args[name] = JSONValue(value);
        } else {
            start = i;
            while (i < text.length && text[i] != ',') ++i;
            auto literal = text[start .. i];
            auto value = parseJSON(literal);
            enforce(value.type == JSONType.integer || value.type == JSONType.float_ ||
                value.type == JSONType.null_ || value.type == JSONType.true_ || value.type == JSONType.false_,
                "Expected scalar literal");
            args[name] = value;
        }
        if (i == text.length) break;
        enforce(text[i++] == ',' && i < text.length, "Invalid parameter separator");
    }
    enforce(args.length == def.parameters.length, "Missing parameter");
    return JSONValue(args);
}
private void respond(scope HTTPServerResponse res, int status, JSONValue value) {
    res.statusCode = status;
    res.headers["OData-Version"] = "4.0";
    if (status == 204) res.writeVoidBody();
    else res.writeBody(value.toString(), "application/json;odata.metadata=minimal");
}
private void fail(scope HTTPServerResponse res, int status) {
    respond(res,status,JSONValue(["error":JSONValue(["code":"OperationError","message":"Operation rejected"])]));
}
void mountOperation(URLRouter router, string prefix, string root, OperationRegistry registry, OperationDefinition def) {
    auto path = prefix ~ "/" ~ def.name;
    void handle(scope HTTPServerRequest req, scope HTTPServerResponse res) {
        JSONValue args;
        try {
            if (def.kind == OperationKind.function_) {
                args = parseFunctionArguments(req.params["operationArgs"],def);
            } else {
                auto ct = req.headers.get("Content-Type","");
                if (!(ct == "application/json" || ct.startsWith("application/json;"))) { fail(res,415); return; }
                auto length = req.headers.get("Content-Length","").to!size_t;
                if (length > 1024*1024) { fail(res,413); return; }
                auto body = req.bodyReader.readAllUTF8();
                enforce(body.length == length, "Invalid length");
                args = parseJSON(body);
            }
        } catch (Exception e) { fail(res,400); return; }
        JSONValue result;
        try { result = registry.invoke(def.name,def.kind,args); }
        catch (ODataError e) { fail(res,e.status >= 400 && e.status <= 599 ? e.status : 500); return; }
        catch (Exception e) { fail(res,500); return; }
        if (!def.returnType.length) respond(res,204,JSONValue(null));
        else respond(res,200,JSONValue(["@odata.context":JSONValue(root ~ "$metadata#" ~ def.returnType),"value":result]));
    }
    if (def.kind == OperationKind.action) router.post(path,&handle);
    else router.get(path ~ ":operationArgs",&handle);
}
unittest {
    import vibe.odata.edm.model : EdmProperty;
    auto d = OperationDefinition("Check",OperationKind.function_,[EdmProperty("Name","Edm.String"),EdmProperty("ID","Edm.Int32")],"Edm.Boolean");
    auto args = parseFunctionArguments("(ID=1,Name='O''Neil,a=b')",d);
    assert(args["Name"].str == "O'Neil,a=b" && args["ID"].integer == 1);
    assertThrown(parseFunctionArguments("(ID=1,ID=2)",d));
    assertThrown(parseFunctionArguments("(ID=1)",d));
    assertThrown(parseFunctionArguments("(ID=1,Name='x',)",d));
}
