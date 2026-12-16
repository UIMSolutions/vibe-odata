import vibe.vibe;
import vibe.odata;
import std.json : JSONValue, JSONType;
void main() {
    runTask(delegate void() nothrow {
        scope(exit) exitEventLoop();
        try {
        auto client = new ODataClient("http://127.0.0.1:8080/odata");
        assert(client.invokeFunction!bool("CheckAvailability",["ID":JSONValue(1)]));
        assert(!client.invokeFunction!bool("CheckAvailability",["ID":JSONValue(0)]));
        assert(client.invokeAction("ReleaseOrder",["ID":JSONValue(1)]).type == JSONType.null_);
        bool rejected;
        try client.invokeFunction!bool("CheckAvailability",["ID":JSONValue(2147483648L)]);
        catch (ODataError e) { rejected = e.status == 400; }
        assert(rejected);
        } catch (Exception e) { assert(false, e.msg); }
    });
    runApplication();
}
