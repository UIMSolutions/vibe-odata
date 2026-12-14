module vibe.odata.csdl.generator;
import vibe.odata.edm.model;
import std.conv : to;
string generateCsdl(const EdmModel model) {
    model.validate();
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
    xml ~= "<EntityContainer Name=\"" ~ model.containerName ~ "\">";
    foreach (e; model.entities) xml ~= "<EntitySet Name=\"" ~ e.setName ~ "\" EntityType=\"" ~ model.namespaceName ~ "." ~ e.name ~ "\"/>";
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
