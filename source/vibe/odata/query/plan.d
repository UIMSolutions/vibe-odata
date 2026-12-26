module vibe.odata.query.plan;
import vibe.odata.core : Query;
import vibe.odata.edm.model;
import vibe.odata.query.filter;
import std.json;
import std.string : split, strip;
import std.algorithm : canFind, sort;
import std.exception : enforce, assertThrown;

struct OrderBy {
    EdmProperty property;
    bool descending;
}
struct QueryResult {
    JSONValue[] values;
    long count = -1;
}
final class QueryPlan {
    private FilterExpr filter_;
    private string[] select_;
    private OrderBy[] order_;
    private size_t skip_, top_;
    private bool count_;
    private this() {}
    const(FilterExpr) filter() const { return filter_; }
    const(string)[] selection() const { return select_; }
    const(OrderBy)[] ordering() const { return order_; }
    size_t skip() const { return skip_; }
    size_t top() const { return top_; }
    bool count() const { return count_; }
}
private EdmProperty lookup(EdmEntity entity, string name) {
    foreach (p; entity.properties) if (p.name == name) return p;
    throw new Exception("Unknown query property");
}
private bool sortable(string type) {
    return ["Edm.Byte","Edm.SByte","Edm.Int16","Edm.Int32","Edm.Int64","Edm.String","Edm.Boolean"].canFind(type);
}
QueryPlan buildQueryPlan(Query q, EdmEntity entity, size_t defaultTop = 100, size_t maxTop = 1000) {
    EdmModel model; model.entities ~= entity; model.validate();
    enforce(q.expand.length == 0, "Expand unsupported");
    enforce(q.search.length == 0 && q.customOptions.length == 0,
        "Client search/custom options unsupported by local query planner");
    enforce(q.top >= -1 && q.skip >= -1 && defaultTop <= maxTop && maxTop <= 10000, "Invalid paging");
    enforce(q.select.length <= 4096 && q.orderby.length <= 4096, "Query option too large");
    auto plan = new QueryPlan;
    plan.top_ = q.top == -1 ? defaultTop : cast(size_t)q.top;
    enforce(plan.top_ <= maxTop, "Top exceeds limit");
    plan.skip_ = q.skip == -1 ? 0 : cast(size_t)q.skip;
    plan.count_ = q.count;
    if (q.filter.length) plan.filter_ = parseFilter(q.filter, entity);
    if (q.select.length) foreach (part; q.select.split(",")) {
        auto name = part.strip();
        lookup(entity, name);
        enforce(!plan.select_.canFind(name), "Duplicate select property");
        plan.select_ ~= name;
    }
    bool[string] ordered;
    if (q.orderby.length) foreach (part; q.orderby.split(",")) {
        auto words = part.split();
        enforce(words.length == 1 || words.length == 2, "Invalid orderby");
        auto p = lookup(entity, words[0]);
        enforce(sortable(p.type) && !(p.name in ordered), "Unsupported or duplicate order property");
        bool desc;
        if (words.length == 2) {
            enforce(words[1] == "asc" || words[1] == "desc", "Invalid sort direction");
            desc = words[1] == "desc";
        }
        ordered[p.name] = true;
        plan.order_ ~= OrderBy(p, desc);
    }
    // Append keys to make paging deterministic for unique entity keys.
    foreach (p; entity.properties) if (p.key && !(p.name in ordered)) {
        enforce(sortable(p.type), "Unsupported key ordering");
        plan.order_ ~= OrderBy(p, false);
    }
    return plan;
}
private int cmp(T)(T a, T b) { return a < b ? -1 : a > b ? 1 : 0; }
private const(JSONValue)* checkedValue(const JSONValue row, const EdmProperty p) {
    enforce(row.type == JSONType.object, "Expected entity object");
    auto v = p.name in row.object;
    enforce(v !is null, "Missing order property");
    if (v.type == JSONType.null_) enforce(p.nullable, "Unexpected null");
    else if (p.type == "Edm.String") enforce(v.type == JSONType.string, "Invalid string");
    else if (p.type == "Edm.Boolean") enforce(v.type == JSONType.true_ || v.type == JSONType.false_, "Invalid boolean");
    else {
        enforce(v.type == JSONType.integer, "Invalid integer");
        auto n = v.integer;
        switch (p.type) {
            case "Edm.Byte": enforce(n >= 0 && n <= 255); break;
            case "Edm.SByte": enforce(n >= -128 && n <= 127); break;
            case "Edm.Int16": enforce(n >= short.min && n <= short.max); break;
            case "Edm.Int32": enforce(n >= int.min && n <= int.max); break;
            default: break;
        }
    }
    return v;
}
private int compareRows(const JSONValue a, const JSONValue b, const QueryPlan plan) {
    foreach (order; plan.ordering()) {
        auto x = checkedValue(a, order.property);
        auto y = checkedValue(b, order.property);
        int c;
        if (x.type == JSONType.null_ || y.type == JSONType.null_)
            c = cmp(x.type != JSONType.null_, y.type != JSONType.null_);
        else if (order.property.type == "Edm.String") c = cmp(x.str, y.str);
        else if (order.property.type == "Edm.Boolean") c = cmp(x.type == JSONType.true_, y.type == JSONType.true_);
        else c = cmp(x.integer, y.integer);
        if (c) return order.descending ? -c : c;
    }
    return 0;
}
interface QueryProvider {
    QueryResult execute(const QueryPlan plan);
}
QueryResult executeQuery(const QueryPlan plan, JSONValue[] rows) {
    enforce(plan !is null, "Missing query plan");
    JSONValue[] matched;
    foreach (row; rows) {
        enforce(row.type == JSONType.object, "Expected entity object");
        if (plan.filter() !is null && !matchesFilter(plan.filter(), row)) continue;
        foreach (order; plan.ordering()) checkedValue(row, order.property);
        matched ~= row;
    }
    matched.sort!((a,b) => compareRows(a,b,plan) < 0);
    QueryResult result;
    if (plan.count()) result.count = cast(long)matched.length;
    auto start = plan.skip() < matched.length ? plan.skip() : matched.length;
    auto length = plan.top() < matched.length-start ? plan.top() : matched.length-start;
    foreach (row; matched[start .. start+length]) {
        if (!plan.selection().length) result.values ~= row;
        else {
            JSONValue[string] projected;
            foreach (name; plan.selection()) {
                auto v = name in row.object;
                enforce(v !is null, "Missing selected property");
                projected[name] = *v;
            }
            result.values ~= JSONValue(projected);
        }
    }
    return result;
}
unittest {
    import std.json : parseJSON;
    EdmEntity e = EdmEntity("Product","Products",[
        EdmProperty("ID","Edm.Int32",true),
        EdmProperty("Name","Edm.String"),
        EdmProperty("Quantity","Edm.Int32")]);
    auto rows = [parseJSON(`{"ID":3,"Name":"B","Quantity":5}`),
                 parseJSON(`{"ID":2,"Name":"A","Quantity":5}`),
                 parseJSON(`{"ID":1,"Name":"C","Quantity":2}`)];
    Query q;
    q.filter = "Quantity gt 2"; q.orderby = "Quantity desc";
    q.select = "ID,Name"; q.count = true; q.top = 1;
    auto result = executeQuery(buildQueryPlan(q,e),rows);
    assert(result.count == 2 && result.values.length == 1);
    assert(result.values[0]["ID"].integer == 2);
    assert(!("Quantity" in result.values[0].object));
    q.skip = 1;
    assert(executeQuery(buildQueryPlan(q,e),rows).values[0]["ID"].integer == 3);
    q.top = 0;
    assert(executeQuery(buildQueryPlan(q,e),rows).values.length == 0);
    q.top = 1001; assertThrown(buildQueryPlan(q,e));
    q.top = 1; q.orderby = "Missing"; assertThrown(buildQueryPlan(q,e));
    q.orderby = "ID"; q.select = "ID,ID"; assertThrown(buildQueryPlan(q,e));
    q = Query.init; q.search = "term"; assertThrown(buildQueryPlan(q,e));
    q = Query.init; q.customOptions = ["lang":"de"]; assertThrown(buildQueryPlan(q,e));
}
