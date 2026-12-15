import generated.odata;
import vibe.odata;
void main() {
    auto product = Entity_version(7, "Notebook");
    auto json = encodeEntity(product);
    assert(json["ID"].integer == 7);
    assert(json["class"].str == "Notebook");
    auto decoded = decodeEntity!Entity_version(json);
    assert(decoded.field_ID == 7 && decoded.field_class == "Notebook");
    auto client = new ODataClient("http://localhost:8080/odata");
    auto set = client.entitySet!Entity_version();
}
