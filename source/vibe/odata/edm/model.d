module vibe.odata.edm.model;
import vibe.odata.core : requireIdentifier;
import std.exception : enforce, assertThrown;
import std.string : split;

struct EdmProperty {
    string name;
    string type;
    bool key;
    bool nullable;
    int maxLength = -1;
}
struct EdmEntity {
    string name;
    string setName;
    EdmProperty[] properties;
}
struct EdmModel {
    string namespaceName = "Default";
    string containerName = "Container";
    EdmEntity[] entities;
    void validate() const {
        foreach (part; namespaceName.split(".")) requireIdentifier(part);
        requireIdentifier(containerName);
        bool[string] types, sets;
        foreach (e; entities) {
            requireIdentifier(e.name); requireIdentifier(e.setName);
            enforce(!(e.name in types) && !(e.setName in sets) && e.name != containerName, "Duplicate entity type or set");
            types[e.name] = true; sets[e.setName] = true;
            bool[string] names;
            size_t keys;
            foreach (p; e.properties) {
                requireIdentifier(p.name);
                enforce(!(p.name in names), "Duplicate property"); names[p.name] = true;
                switch (p.type) {
                    case "Edm.String": case "Edm.Boolean": case "Edm.Byte": case "Edm.SByte":
                    case "Edm.Int16": case "Edm.Int32": case "Edm.Int64":
                    case "Edm.Single": case "Edm.Double": break;
                    default: enforce(false, "Unsupported EDM type: " ~ p.type);
                }
                enforce(p.maxLength == -1 || (p.type == "Edm.String" && p.maxLength > 0), "Invalid MaxLength");
                if (p.key) {
                    enforce(!p.nullable && p.type != "Edm.Single" && p.type != "Edm.Double", "Invalid key"); ++keys;
                }
            }
            enforce(keys > 0, "Entity requires a key");
        }
    }
}
unittest {
    EdmModel m;
    m.entities ~= EdmEntity("Product", "Products", [EdmProperty("ID", "Edm.Int32", true)]);
    m.validate();
    m.entities[0].properties[0].key = false;
    assertThrown(m.validate());
    m.entities[0].properties[0].key = true;
    m.entities[0].properties ~= m.entities[0].properties[0];
    assertThrown(m.validate());
}
