import vibe.vibe;
import vibe.odata;
import std.json : JSONValue;
@ODataEntity("Products")
struct Product {
    @ODataProperty("ID") @ODataKey() int id;
    @ODataProperty("Name") string name;
}
class Products : EntityProvider {
    JSONValue[] list() {
        return [encodeEntity(Product(1, "Notebook")), encodeEntity(Product(2, "Monitor"))];
    }
}
void main() {
    auto router = new URLRouter;
    EdmModel model;
    model.namespaceName = "Demo";
    model.entities ~= describeEntity!Product();
    auto service = new ODataService("http://localhost:8080/odata/", generateCsdl(model));
    service.add("Products", new Products);
    service.mount(router, "/odata");
    auto settings = new HTTPServerSettings;
    settings.port = 8080;
    settings.bindAddresses = ["127.0.0.1"];
    listenHTTP(settings, router);
    runApplication();
}
