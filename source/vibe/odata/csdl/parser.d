module vibe.odata.csdl.parser;

import vibe.odata.edm.model;
import std.exception : enforce, assertThrown;
import std.conv : to;
import std.string : strip, indexOf, startsWith;
import std.algorithm : canFind;

// Deliberately limited XML profile: no DTD, entities, comments,
// namespace aliases, mixed content or processing instructions.
private struct Node {
    string name;
    string[string] attrs;
    Node[] children;
}
private struct Reader {
    string input;
    size_t pos, nodes;
    void whitespace() {
        while (pos < input.length && " \t\r\n".canFind(input[pos])) ++pos;
    }
    bool take(string token) {
        if (input[pos .. $].startsWith(token)) {
            pos += token.length;
            return true;
        }
        return false;
    }
    void expect(string token) {
        enforce(take(token), "Unexpected XML token");
    }
    string name() {
        auto start = pos;
        while (pos < input.length) {
            char c = input[pos];
            if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                  (c >= '0' && c <= '9') || "_:.-".canFind(c))) break;
            ++pos;
        }
        enforce(pos > start, "Expected XML name");
        return input[start .. pos];
    }
    Node element(size_t depth = 0) {
        enforce(depth < 16 && ++nodes <= 20000, "XML complexity limit");
        expect("<");
        Node n;
        n.name = name();
        while (true) {
            auto before = pos;
            whitespace();
            if (take("/>")) return n;
            if (take(">")) break;
            enforce(pos > before, "Expected attribute separator");
            auto key = name();
            enforce(!(key in n.attrs), "Duplicate XML attribute");
            whitespace(); expect("="); whitespace();
            enforce(pos < input.length && (input[pos] == '"' || input[pos] == '\''), "Expected quoted attribute");
            auto quote = input[pos++];
            auto start = pos;
            while (pos < input.length && input[pos] != quote) {
                enforce(input[pos] >= 32 && input[pos] != '<' && input[pos] != '&', "Unsupported attribute character");
                ++pos;
            }
            enforce(pos < input.length, "Unterminated attribute");
            n.attrs[key] = input[start .. pos];
            ++pos;
        }
        while (true) {
            whitespace();
            if (take("</")) {
                enforce(name() == n.name, "Mismatched XML tag");
                whitespace(); expect(">");
                return n;
            }
            n.children ~= element(depth + 1);
        }
    }
}
private string required(const Node n, string key) {
    auto p = key in n.attrs;
    enforce(p !is null && (*p).length > 0, "Missing CSDL attribute: " ~ key);
    return *p;
}
private void shape(const Node n, string expected, string[] allowed, bool leaf = false) {
    enforce(n.name == expected, "Unsupported CSDL element: " ~ n.name);
    foreach (key, value; n.attrs) enforce(allowed.canFind(key), "Unsupported CSDL attribute: " ~ key);
    if (leaf) enforce(n.children.length == 0, "Unexpected child element");
}
private const(Node) onlyChild(const Node n) {
    enforce(n.children.length == 1, "Expected exactly one child");
    return n.children[0];
}
EdmModel parseCsdl(string xml) {
    enforce(xml.length <= 2 * 1024 * 1024, "CSDL size limit");
    Reader r = Reader(xml);
    r.whitespace();
    // Accept only common UTF-8 XML declaration spellings.
    if (r.take("<?xml")) {
        auto end = r.input[r.pos .. $].indexOf("?>");
        enforce(end >= 0, "Unterminated XML declaration");
        auto declaration = r.input[r.pos .. r.pos + cast(size_t)end].strip();
        enforce(declaration == `version="1.0" encoding="utf-8"` ||
                declaration == `version="1.0" encoding="UTF-8"` ||
                declaration == `version="1.0"`, "Unsupported XML declaration");
        r.pos += cast(size_t)end + 2;
    }
    r.whitespace();
    auto root = r.element();
    r.whitespace();
    enforce(r.pos == xml.length, "Trailing XML content");
    shape(root, "edmx:Edmx", ["Version", "xmlns:edmx"]);
    enforce(required(root, "Version") == "4.0", "Only OData 4.0 supported");
    enforce(required(root, "xmlns:edmx") == "http://docs.oasis-open.org/odata/ns/edmx", "Invalid EDMX namespace");
    auto data = onlyChild(root);
    shape(data, "edmx:DataServices", []);
    auto schema = onlyChild(data);
    shape(schema, "Schema", ["Namespace", "xmlns"]);
    enforce(required(schema, "xmlns") == "http://docs.oasis-open.org/odata/ns/edm", "Invalid EDM namespace");
    EdmModel model;
    model.namespaceName = required(schema, "Namespace");
    bool containerSeen;
    string[string] sets;
    foreach (child; schema.children) {
        if (child.name == "EntityContainer") {
            enforce(!containerSeen, "Multiple containers");
            containerSeen = true;
            shape(child, "EntityContainer", ["Name"]);
            model.containerName = required(child, "Name");
            foreach (s; child.children) {
                shape(s, "EntitySet", ["Name", "EntityType"], true);
                auto type = required(s, "EntityType");
                enforce(!(type in sets), "Multiple sets for one type unsupported");
                sets[type] = required(s, "Name");
            }
        } else {
            shape(child, "EntityType", ["Name"]);
            EdmEntity entity;
            entity.name = required(child, "Name");
            bool keySeen;
            bool[string] keys;
            foreach (p; child.children) {
                if (p.name == "Key") {
                    enforce(!keySeen, "Duplicate key declaration");
                    keySeen = true;
                    shape(p, "Key", []);
                    foreach (refNode; p.children) {
                        shape(refNode, "PropertyRef", ["Name"], true);
                        auto key = required(refNode, "Name");
                        enforce(!(key in keys), "Duplicate key reference");
                        keys[key] = true;
                    }
                } else {
                    shape(p, "Property", ["Name", "Type", "Nullable", "MaxLength"], true);
                    EdmProperty property;
                    property.name = required(p, "Name");
                    property.type = required(p, "Type");
                    property.nullable = true;
                    if (auto v = "Nullable" in p.attrs) {
                        enforce(*v == "true" || *v == "false", "Invalid Nullable");
                        property.nullable = *v == "true";
                    }
                    if (auto v = "MaxLength" in p.attrs) {
                        property.maxLength = (*v).to!int;
                        enforce(property.maxLength > 0, "Invalid MaxLength");
                    }
                    entity.properties ~= property;
                }
            }
            foreach (ref p; entity.properties) {
                p.key = (p.name in keys) !is null;
                if (p.key) keys.remove(p.name);
            }
            enforce(keys.length == 0, "Unknown key property");
            model.entities ~= entity;
        }
    }
    enforce(containerSeen, "Missing EntityContainer");
    foreach (ref entity; model.entities) {
        auto qualified = model.namespaceName ~ "." ~ entity.name;
        auto set = qualified in sets;
        enforce(set !is null, "Missing EntitySet");
        entity.setName = *set;
        sets.remove(qualified);
    }
    enforce(sets.length == 0, "Unknown EntityType");
    model.validate();
    return model;
}
unittest {
    import vibe.odata.csdl.generator : generateCsdl;
    import std.string : replace;
    EdmModel m;
    m.namespaceName = "Demo.Test";
    m.entities ~= EdmEntity("Product", "Products", [
        EdmProperty("ID", "Edm.Int32", true),
        EdmProperty("Code", "Edm.String", true, false, 20),
        EdmProperty("Name", "Edm.String", false, true, 80)]);
    auto xml = generateCsdl(m);
    assert(generateCsdl(parseCsdl(xml)) == xml);
    assertThrown(parseCsdl(xml.replace("PropertyRef Name=\"ID\"", "PropertyRef Name=\"Unknown\"")));
    assertThrown(parseCsdl(xml.replace("Nullable=\"false\"", "Nullable=\"true\"")));
    assertThrown(parseCsdl(xml.replace("Edm.Int32", "Edm.Decimal")));
    assertThrown(parseCsdl(xml.replace("Demo.Test.Product", "Other.Product")));
    assertThrown(parseCsdl(xml.replace("</EntityType>", "<NavigationProperty Name=\"Other\"/></EntityType>")));
    assertThrown(parseCsdl("<!DOCTYPE x [<!ENTITY x SYSTEM \"file:///etc/passwd\">]>" ~ xml));
    assertThrown(parseCsdl(xml ~ "<extra/>"));
    assertThrown(parseCsdl(xml[0 .. $-1]));
}
