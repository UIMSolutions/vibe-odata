import vibe.vibe;
import vibe.odata;
import std.json : JSONValue;
class Products : EntityProvider {
    JSONValue[] list() {
        return [JSONValue(["ID":JSONValue(1), "Name":JSONValue("Notebook")]), JSONValue(["ID":JSONValue(2), "Name":JSONValue("Monitor")])];
    }
}
void main() {
    auto router = new URLRouter;
    auto service = new ODataService("http://localhost:8080/odata/", `<?xml version="1.0" encoding="utf-8"?>
<edmx:Edmx Version="4.0" xmlns:edmx="http://docs.oasis-open.org/odata/ns/edmx"><edmx:DataServices><Schema Namespace="Demo" xmlns="http://docs.oasis-open.org/odata/ns/edm"><EntityType Name="Product"><Key><PropertyRef Name="ID"/></Key><Property Name="ID" Type="Edm.Int32" Nullable="false"/><Property Name="Name" Type="Edm.String"/></EntityType><EntityContainer Name="Container"><EntitySet Name="Products" EntityType="Demo.Product"/></EntityContainer></Schema></edmx:DataServices></edmx:Edmx>`);
    service.add("Products", new Products);
    service.mount(router, "/odata");
    auto settings = new HTTPServerSettings;
    settings.port = 8080;
    settings.bindAddresses = ["127.0.0.1"];
    listenHTTP(settings, router);
    runApplication();
}
