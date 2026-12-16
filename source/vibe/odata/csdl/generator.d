module vibe.odata.csdl.generator;
import vibe.odata.edm.model;
import std.conv : to;
import vibe.odata.operation.registry : OperationDefinition, OperationKind, validateOperation;
import std.exception : enforce;
string generateCsdl(const EdmModel model) {
    return generateCsdl(model, []);
}
string generateCsdl(const EdmModel model, const(OperationDefinition)[] operations) {
    model.validate();
    bool[string] names;
    foreach (e; model.entities) names[e.setName] = true;
    foreach (op; operations) {
        validateOperation(op);
        enforce(!(op.name in names) && op.name != model.containerName, "Operation import name conflict");
        foreach (e; model.entities) enforce(op.name != e.name, "Operation type name conflict");
        names[op.name] = true;
    }
    string xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" ~
        "<edmx:Edmx Version=\"4.0\" xmlns:edmx=\"http://docs.oasis-open.org/odata/ns/edmx\"><edmx:DataServices>" ~
        "<Schema Namespace=\"" ~ model.namespaceName ~ "\" xmlns=\"http://docs.oasis-open.org/odata/ns/edm\">";
    foreach (e; model.entities) {
        xml ~= "<EntityType Name=\"" ~ e.name ~ "\"><Key>";
        foreach (p; e.properties) if (p.key) xml ~= "<PropertyRef Name=\"" ~ p.name ~ "\"/>";
        xml ~= "</Key>";
        foreach (p; e.properties) {
            xml ~= "<Property Name=\"" ~ p.name ~ "\" Type=\"" ~ p.type ~ "\" Nullable=\"" ~ (p.nullable ? "true" : "false") ~ "\"";
            if (p.maxLength > 0) xml ~= " MaxLength=\"" ~ p.maxLength.to!string ~ "\"";
            xml ~= "/>";
        }
        xml ~= "</EntityType>";
    }
    foreach (op; operations) {
        auto element = op.kind == OperationKind.action ? "Action" : "Function";
        xml ~= "<" ~ element ~ " Name=\"" ~ op.name ~ "\">";
        foreach (p; op.parameters)
            xml ~= "<Parameter Name=\"" ~ p.name ~ "\" Type=\"" ~ p.type ~ "\" Nullable=\"" ~ (p.nullable ? "true" : "false") ~ "\"/>";
        if (op.returnType.length)
            xml ~= "<ReturnType Type=\"" ~ op.returnType ~ "\" Nullable=\"" ~ (op.returnNullable ? "true" : "false") ~ "\"/>";
        xml ~= "</" ~ element ~ ">";
    }
    xml ~= "<EntityContainer Name=\"" ~ model.containerName ~ "\">";
    foreach (e; model.entities) xml ~= "<EntitySet Name=\"" ~ e.setName ~ "\" EntityType=\"" ~ model.namespaceName ~ "." ~ e.name ~ "\"/>";
    foreach (op; operations) {
        auto element = op.kind == OperationKind.action ? "Action" : "Function";
        xml ~= "<" ~ element ~ "Import Name=\"" ~ op.name ~ "\" " ~ element ~ "=\"" ~ model.namespaceName ~ "." ~ op.name ~ "\"/>";
    }
    return xml ~ "</EntityContainer></Schema></edmx:DataServices></edmx:Edmx>";
}
unittest {
    import std.string : indexOf;
    import std.exception : assertThrown;
    EdmModel m;
    m.entities ~= EdmEntity("Product", "Products", [EdmProperty("ID", "Edm.Int32", true)]);
    assert(generateCsdl(m).indexOf("EntityType=\"Default.Product\"") >= 0);
    m.entities[0].properties[0].nullable = true;
    assertThrown(generateCsdl(m));
}

unittest {
    import std.string : indexOf;
    import std.exception : assertThrown;
    EdmModel m;
    m.namespaceName = "Demo";
    m.entities ~= EdmEntity("Product","Products",[EdmProperty("ID","Edm.Int32",true)]);
    OperationDefinition[] ops = [
        OperationDefinition("Available",OperationKind.function_,[EdmProperty("ID","Edm.Int32")],"Edm.Boolean"),
        OperationDefinition("Release",OperationKind.action,[],"")];
    auto xml = generateCsdl(m,ops);
    assert(xml.indexOf("<Function Name=\"Available\">") >= 0);
    assert(xml.indexOf("<Parameter Name=\"ID\" Type=\"Edm.Int32\" Nullable=\"false\"/>") >= 0);
    assert(xml.indexOf("<ReturnType Type=\"Edm.Boolean\" Nullable=\"false\"/>") >= 0);
    assert(xml.indexOf("<ActionImport Name=\"Release\" Action=\"Demo.Release\"/>") >= 0);
    assert(xml.indexOf("<FunctionImport Name=\"Available\" Function=\"Demo.Available\"/>") >= 0);
    assert(generateCsdl(m,[]) == generateCsdl(m));
    ops[0].name = "Products"; assertThrown(generateCsdl(m,ops));
    ops[0].name = "Release"; assertThrown(generateCsdl(m,ops));
}
