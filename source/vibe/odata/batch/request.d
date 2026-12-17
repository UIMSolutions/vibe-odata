module vibe.odata.batch.request;
import vibe.odata.batch.multipart;
import vibe.odata.batch.changeset;
import vibe.odata.edm.model;
import vibe.odata.entity.key;
import vibe.odata.core : requireIdentifier;
import std.json;
import std.string : indexOf, split, strip, toLower;
import std.conv : to;
import std.exception : enforce, assertThrown;

private string decodeSuffix(string text) {
    string result;
    int hex(char c) {
        if (c >= '0' && c <= '9') return c-'0';
        if (c >= 'a' && c <= 'f') return c-'a'+10;
        if (c >= 'A' && c <= 'F') return c-'A'+10;
        return -1;
    }
    for (size_t i; i < text.length; ++i) {
        char c = text[i];
        if (c == '%') {
            enforce(i+2 < text.length && hex(text[i+1]) >= 0 && hex(text[i+2]) >= 0,"Invalid URL escape");
            c = cast(char)(hex(text[i+1])*16+hex(text[i+2]));
            i += 2;
        }
        enforce(c >= 32 && c != 127,"Invalid decoded character");
        result ~= c;
    }
    return result;
}

// Strict service-relative CRUD requests only. No forwarding to HTTP clients.
ChangeOperation parseChangeRequest(MimePart part, EdmModel model) {
    return parseChangeRequestResolved(part, model, null);
}

// Resolver is invoked only for an exact, previously registered $Content-ID.
package ChangeOperation parseChangeRequestResolved(MimePart part, EdmModel model, string delegate(string) resolve) {
    enforce(!part.children.length && part.headers.get("content-type","").toLower == "application/http","Expected HTTP leaf");
    auto id = part.headers.get("content-id","");
    enforce(id.length && id.length <= 64,"Missing or oversized Content-ID");
    foreach (c; id) enforce((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') ||
        (c >= 'a' && c <= 'z') || c == '_',"Unsupported Content-ID");
    // Internal identifiers have an alphabetic prefix; numeric MIME IDs are legal.
    auto raw = part.body;
    enforce(raw.length <= 1024*1024,"HTTP part too large");
    auto end = raw.indexOf("\r\n");
    enforce(end > 0 && end <= 4096,"Invalid request line");
    auto fields = raw[0..end].split(" ");
    enforce(fields.length == 3 && fields[2] == "HTTP/1.1","Invalid request line");
    ChangeOperation op;
    op.id = "id_" ~ id;
    switch (fields[0]) {
        case "POST": op.method = ChangeMethod.create; break;
        case "PUT": op.method = ChangeMethod.replace; break;
        case "PATCH": op.method = ChangeMethod.patch; break;
        case "DELETE": op.method = ChangeMethod.remove; break;
        default: throw new Exception("Unsupported changeset method");
    }
    auto target = fields[1];
    if (target.length && target[0] == '
    enforce(target.length && target.length <= 4096,"Invalid target");
    foreach (c; target) enforce(c > 32 && c < 127 && c != '/' && c != '\\' && c != '?' && c != '#',"Unsupported target");
    auto paren = target.indexOf("(");
    op.entitySet = paren < 0 ? target : target[0..paren];
    requireIdentifier(op.entitySet);
    bool found;
    EdmEntity schema;
    foreach (e; model.entities) if (e.setName == op.entitySet) { schema = e; found = true; break; }
    enforce(found,"Unknown entity set");
    if (op.method == ChangeMethod.create) enforce(paren < 0,"Unexpected create key");
    else {
        enforce(paren >= 0,"Missing key");
        op.key = parseEntityKey(decodeSuffix(target[paren..$]),schema);
    }
    auto remaining = raw[end+2..$];
    string[string] headers;
    size_t headerBytes;
    while (true) {
        end = remaining.indexOf("\r\n");
        enforce(end >= 0,"Missing header terminator");
        headerBytes += cast(size_t)end+2;
        enforce(headerBytes <= 8192,"Embedded headers too large");
        auto line = remaining[0..end];
        remaining = remaining[end+2..$];
        if (!line.length) break;
        auto colon = line.indexOf(":");
        enforce(colon > 0,"Invalid embedded header");
        auto name = line[0..colon].toLower;
        enforce(name == "content-type" || name == "content-length" || name == "if-match" || name == "accept" || name == "odata-version","Unsupported embedded header");
        enforce(!(name in headers),"Duplicate embedded header");
        auto value = line[colon+1..$].strip;
        foreach (c; value) enforce(c >= 32 && c < 127,"Invalid header value");
        headers[name] = value;
    }
    if (auto length = "content-length" in headers) {
        enforce((*length).length && (*length).length <= 7,"Invalid content length");
        foreach (c; *length) enforce(c >= '0' && c <= '9',"Invalid content length");
        enforce((*length).to!size_t == remaining.length,"Content length mismatch");
    }
    op.ifMatch = headers.get("if-match","");
    if (op.method == ChangeMethod.remove) enforce(!remaining.length,"Unexpected delete body");
    else {
        enforce(headers.get("content-type","").toLower == "application/json","Expected JSON body");
        op.payload = parseJSON(remaining);
        enforce(op.payload.type == JSONType.object,"Expected JSON object");
    }
    return op;
}
ChangeOperation[] parseChangeSet(MimePart part, EdmModel model) {
    enforce(part.children.length && part.children.length <= 100,"Invalid changeset size");
    ChangeOperation[] result;
    bool[string] seen;
    foreach (child; part.children) {
        auto op = parseChangeRequest(child,model);
        enforce(!(op.id in seen),"Duplicate Content-ID");
        seen[op.id] = true;
        result ~= op;
    }
    return result;
}
unittest {
    EdmModel model;
    model.entities = [EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true)])];
    MimePart part;
    part.headers = ["content-type":"application/http","content-id":"1"];
    part.body = "POST Products HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: 8\r\n\r\n{\"ID\":1}";
    auto op = parseChangeRequest(part,model);
    assert(op.id == "id_1" && op.payload["ID"].integer == 1 && op.method == ChangeMethod.create);
    part.body = "DELETE Products(1) HTTP/1.1\r\nIf-Match: *\r\n\r\n";
    op = parseChangeRequest(part,model);
    assert(op.key["ID"].integer == 1 && op.ifMatch == "*");
    part.body = "DELETE https://example.com/Products(1) HTTP/1.1\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nContent-Length: 1\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nIf-Match: *\r\nIf-Match: x\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
}
) {
        enforce(resolve !is null && target.length > 1, "Unsupported Content-ID reference");
        target = resolve(target[1..$]);
    }
    enforce(target.length && target.length <= 4096,"Invalid target");
    foreach (c; target) enforce(c > 32 && c < 127 && c != '/' && c != '\\' && c != '?' && c != '#',"Unsupported target");
    auto paren = target.indexOf("(");
    op.entitySet = paren < 0 ? target : target[0..paren];
    requireIdentifier(op.entitySet);
    bool found;
    EdmEntity schema;
    foreach (e; model.entities) if (e.setName == op.entitySet) { schema = e; found = true; break; }
    enforce(found,"Unknown entity set");
    if (op.method == ChangeMethod.create) enforce(paren < 0,"Unexpected create key");
    else {
        enforce(paren >= 0,"Missing key");
        op.key = parseEntityKey(decodeSuffix(target[paren..$]),schema);
    }
    auto remaining = raw[end+2..$];
    string[string] headers;
    size_t headerBytes;
    while (true) {
        end = remaining.indexOf("\r\n");
        enforce(end >= 0,"Missing header terminator");
        headerBytes += cast(size_t)end+2;
        enforce(headerBytes <= 8192,"Embedded headers too large");
        auto line = remaining[0..end];
        remaining = remaining[end+2..$];
        if (!line.length) break;
        auto colon = line.indexOf(":");
        enforce(colon > 0,"Invalid embedded header");
        auto name = line[0..colon].toLower;
        enforce(name == "content-type" || name == "content-length" || name == "if-match" || name == "accept" || name == "odata-version","Unsupported embedded header");
        enforce(!(name in headers),"Duplicate embedded header");
        auto value = line[colon+1..$].strip;
        foreach (c; value) enforce(c >= 32 && c < 127,"Invalid header value");
        headers[name] = value;
    }
    if (auto length = "content-length" in headers) {
        enforce((*length).length && (*length).length <= 7,"Invalid content length");
        foreach (c; *length) enforce(c >= '0' && c <= '9',"Invalid content length");
        enforce((*length).to!size_t == remaining.length,"Content length mismatch");
    }
    op.ifMatch = headers.get("if-match","");
    if (op.method == ChangeMethod.remove) enforce(!remaining.length,"Unexpected delete body");
    else {
        enforce(headers.get("content-type","").toLower == "application/json","Expected JSON body");
        op.payload = parseJSON(remaining);
        enforce(op.payload.type == JSONType.object,"Expected JSON object");
    }
    return op;
}
ChangeOperation[] parseChangeSet(MimePart part, EdmModel model) {
    enforce(part.children.length && part.children.length <= 100,"Invalid changeset size");
    ChangeOperation[] result;
    bool[string] seen;
    foreach (child; part.children) {
        auto op = parseChangeRequest(child,model);
        enforce(!(op.id in seen),"Duplicate Content-ID");
        seen[op.id] = true;
        result ~= op;
    }
    return result;
}
unittest {
    EdmModel model;
    model.entities = [EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true)])];
    MimePart part;
    part.headers = ["content-type":"application/http","content-id":"1"];
    part.body = "POST Products HTTP/1.1\r\nContent-Type: application/json\r\nContent-Length: 8\r\n\r\n{\"ID\":1}";
    auto op = parseChangeRequest(part,model);
    assert(op.id == "id_1" && op.payload["ID"].integer == 1 && op.method == ChangeMethod.create);
    part.body = "DELETE Products(1) HTTP/1.1\r\nIf-Match: *\r\n\r\n";
    op = parseChangeRequest(part,model);
    assert(op.key["ID"].integer == 1 && op.ifMatch == "*");
    part.body = "DELETE https://example.com/Products(1) HTTP/1.1\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nContent-Length: 1\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
    part.body = "DELETE Products(1) HTTP/1.1\r\nIf-Match: *\r\nIf-Match: x\r\n\r\n";
    assertThrown(parseChangeRequest(part,model));
}
