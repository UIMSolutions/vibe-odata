module vibe.odata.batch.multipart;
import std.exception : enforce, assertThrown;
import std.string : indexOf, strip, toLower, startsWith;
import std.algorithm : canFind;

struct MimePart {
    string[string] headers;
    string body;
    MimePart[] children;
}
private void validateBoundary(string boundary) {
    enforce(boundary.length && boundary.length <= 70, "Invalid MIME boundary length");
    foreach (c; boundary)
        enforce((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                (c >= '0' && c <= '9') || "'()+_,-./:=?".canFind(c),
                "Unsupported MIME boundary character");
}
private string readBoundary(string contentType) {
    auto split = contentType.indexOf(";");
    enforce(split >= 0 && contentType[0..split].strip.toLower == "multipart/mixed",
            "Expected multipart/mixed");
    auto param = contentType[split+1..$].strip;
    auto eq = param.indexOf("=");
    enforce(eq >= 0 && param[0..eq].strip.toLower == "boundary", "Expected boundary parameter");
    auto value = param[eq+1..$].strip;
    if (value.length >= 2 && value[0] == '"' && value[$-1] == '"') value = value[1..$-1];
    validateBoundary(value);
    return value;
}
private string[string] parseHeaders(string text) {
    enforce(text.length <= 8192, "MIME headers too large");
    string[string] headers;
    while (text.length) {
        auto end = text.indexOf("\r\n");
        auto line = end < 0 ? text : text[0..end];
        text = end < 0 ? "" : text[end+2..$];
        auto colon = line.indexOf(":");
        enforce(colon > 0, "Invalid MIME header");
        auto name = line[0..colon].toLower;
        foreach (c; name)
            enforce((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-', "Invalid header name");
        auto value = line[colon+1..$].strip;
        foreach (c; value) enforce(c >= 32 && c < 127, "Invalid MIME header value");
        enforce(!(name in headers) && headers.length < 32, "Duplicate or excessive MIME headers");
        headers[name] = value;
    }
    return headers;
}
private MimePart[] parseLevel(string body, string boundary, size_t depth, ref size_t count) {
    enforce(depth <= 1, "Nested changesets unsupported");
    auto marker = "--" ~ boundary;
    enforce(body.startsWith(marker ~ "\r\n"), "Expected opening boundary");
    body = body[marker.length+2..$];
    MimePart[] parts;
    while (true) {
        enforce(++count <= 200, "Too many MIME parts");
        auto separator = body.indexOf("\r\n\r\n");
        enforce(separator >= 0, "Missing MIME headers");
        MimePart part;
        part.headers = parseHeaders(body[0..separator]);
        auto content = body[separator+4..$];
        auto delimiter = "\r\n" ~ marker;
        size_t searchFrom;
        size_t offset;
        bool found;
        while (searchFrom < content.length) {
            auto pos = content[searchFrom..$].indexOf(delimiter);
            if (pos < 0) break;
            offset = searchFrom + cast(size_t)pos;
            auto tail = content[offset+delimiter.length..$];
            if (tail.startsWith("\r\n") || tail.startsWith("--")) { found = true; break; }
            searchFrom = offset + delimiter.length;
        }
        enforce(found, "Missing closing MIME boundary");
        part.body = content[0..offset];
        auto ct = part.headers.get("content-type","");
        if (ct.toLower.startsWith("multipart/mixed")) {
            enforce(depth == 0, "Nested changesets unsupported");
            auto childBoundary = readBoundary(ct);
            enforce(childBoundary != boundary, "Repeated MIME boundary");
            part.children = parseLevel(part.body,childBoundary,depth+1,count);
        } else {
            enforce(ct.toLower == "application/http", "Unsupported MIME part type");
            enforce(part.headers.get("content-transfer-encoding","").toLower == "binary",
                    "Expected binary transfer encoding");
            enforce(part.body.length <= 1024*1024, "HTTP part too large");
        }
        parts ~= part;
        auto remaining = content[offset+delimiter.length..$];
        if (remaining.startsWith("--")) {
            enforce(remaining == "--" || remaining == "--\r\n", "Unexpected MIME epilogue");
            break;
        }
        enforce(remaining.startsWith("\r\n"), "Invalid boundary line");
        body = remaining[2..$];
    }
    return parts;
}
// Strict OData-oriented subset: CRLF, no preamble/epilogue, binary HTTP
// leaves, and at most one changeset nesting level. No HTTP dispatch.
MimePart[] parseMultipartBatch(string body, string contentType) {
    enforce(body.length <= 4*1024*1024, "Batch body too large");
    size_t count;
    return parseLevel(body,readBoundary(contentType),0,count);
}
unittest {
    auto leaf = "Content-Type: application/http\r\nContent-Transfer-Encoding: binary\r\n\r\nGET Products HTTP/1.1\r\n\r\n";
    auto body = "--batch\r\n" ~ leaf ~ "\r\n--batch--\r\n";
    auto parts = parseMultipartBatch(body,"multipart/mixed; boundary=batch");
    assert(parts.length == 1 && parts[0].body == "GET Products HTTP/1.1\r\n\r\n");
    auto nested = "--batch\r\nContent-Type: multipart/mixed; boundary=changes\r\n\r\n--changes\r\n" ~ leaf ~ "\r\n--changes--\r\n\r\n--batch--\r\n";
    parts = parseMultipartBatch(nested,"multipart/mixed; boundary=\"batch\"");
    assert(parts.length == 1 && parts[0].children.length == 1);
    assertThrown(parseMultipartBatch(body,"multipart/mixed; boundary=wrong"));
    assertThrown(parseMultipartBatch(body[0..$-7],"multipart/mixed; boundary=batch"));
    assertThrown(parseMultipartBatch("--batch\r\nContent-Type: application/http\r\nContent-Type: application/http\r\n\r\nx\r\n--batch--","multipart/mixed; boundary=batch"));
    assertThrown(parseMultipartBatch(body,"multipart/mixed; boundary=batch; extra=x"));
}
