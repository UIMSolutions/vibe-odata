import vibe.vibe;
import vibe.odata;
import std.exception : enforce;
import std.json : JSONValue, JSONType;

void checkOperations() {
    auto client = new ODataClient("http://127.0.0.1:8080/odata");
    foreach (id; [int.min, 0, 1, int.max]) {
        auto available = client.invokeFunction!bool("CheckAvailability", ["ID": JSONValue(id)]);
        enforce(available == (id > 0), "Unexpected availability result");
    }
    auto result = client.invokeAction("ReleaseOrder", ["ID": JSONValue(1)]);
    enforce(result.type == JSONType.null_, "Expected a void action response");
    foreach (id; [-2147483649L, 2147483648L]) {
        try {
            client.invokeFunction!bool("CheckAvailability", ["ID": JSONValue(id)]);
        } catch (ODataError e) {
            enforce(e.status == 400, "Expected HTTP 400 for out-of-range ID");
            continue;
        }
        throw new Exception("Out-of-range ID accepted");
    }
}

void main() {
    Exception failure;
    bool complete;
    runTask(delegate void() nothrow {
        scope(exit) exitEventLoop();
        try {
            checkOperations();
            complete = true;
        } catch (Exception e) {
            failure = e;
        }
    });
    runApplication();
    if (failure !is null) throw failure;
    enforce(complete, "Operation checks did not finish");
}
