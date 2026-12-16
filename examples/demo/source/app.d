import vibe.vibe;
import vibe.odata;
import std.json : JSONValue;
@ODataEntity("Products")
struct Product {
    @ODataProperty("ID") @ODataKey() int id;
    @ODataProperty("Name") string name;
}
@ODataEntity("SiteProducts")
struct SiteProduct {
    @ODataProperty("ID") @ODataKey() int id;
    @ODataProperty("Site") @ODataKey() string site;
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
    model.entities ~= describeEntity!SiteProduct();
    auto service = new ODataService("http://localhost:8080/odata/", model);
    auto store = new MemoryEntityStore(describeEntity!Product());
    store.create(encodeEntity(Product(1, "Notebook")));
    store.create(encodeEntity(Product(2, "Monitor")));
    service.addStore("Products", store);
    service.addStore("SiteProducts", new MemoryEntityStore(describeEntity!SiteProduct()));
    service.addOperation(OperationDefinition("CheckAvailability",OperationKind.function_,
        [EdmProperty("ID","Edm.Int32")],"Edm.Boolean"),
        (JSONValue args) { return JSONValue(args["ID"].integer > 0); });
    service.addOperation(OperationDefinition("ReleaseOrder",OperationKind.action,
        [EdmProperty("ID","Edm.Int32")],""),
        (JSONValue args) { return JSONValue(null); });
    service.mount(router, "/odata");
    auto settings = new HTTPServerSettings;
    settings.port = 8080;
    settings.bindAddresses = ["127.0.0.1"];
    listenHTTP(settings, router);
    runApplication();
}
