module vibe.odata.query.filter;
import vibe.odata.edm.model;
import std.json;
import std.conv : to;
import std.exception : enforce, assertThrown;
import std.algorithm : canFind;

enum FilterKind { compare, conjunction, disjunction, negation }
enum CompareOp { eq, ne, gt, ge, lt, le }

private enum TokenKind { word, number, quoted, open, close, end }
private struct Token { TokenKind kind; string text; }
private bool letter(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}
private bool digit(char c) { return c >= '0' && c <= '9'; }
private Token[] lex(string input) {
    enforce(input.length <= 4096, "Filter size limit");
    Token[] result;
    size_t i;
    while (i < input.length) {
        char c = input[i];
        if (" \t\r\n".canFind(c)) { ++i; continue; }
        enforce(result.length < 256, "Filter token limit");
        if (c == '(' || c == ')') {
            result ~= Token(c == '(' ? TokenKind.open : TokenKind.close, input[i .. i+1]);
            ++i;
        } else if (c == '\'') {
            ++i;
            string value;
            bool closed;
            while (i < input.length) {
                if (input[i] == '\'') {
                    ++i;
                    if (i < input.length && input[i] == '\'') { value ~= '\''; ++i; }
                    else { closed = true; break; }
                } else {
                    enforce(input[i] >= 32, "Control character in string");
                    value ~= input[i++];
                }
            }
            enforce(closed, "Unterminated string");
            result ~= Token(TokenKind.quoted, value);
        } else if (letter(c)) {
            auto start = i++;
            while (i < input.length && (letter(input[i]) || digit(input[i]))) ++i;
            result ~= Token(TokenKind.word, input[start .. i]);
        } else if (digit(c) || c == '-') {
            auto start = i++;
            while (i < input.length && digit(input[i])) ++i;
            enforce(c != '-' || i > start+1, "Invalid integer");
            result ~= Token(TokenKind.number, input[start .. i]);
        } else enforce(false, "Unsupported filter character");
    }
    result ~= Token(TokenKind.end, "");
    return result;
}

// Read-only AST through const accessors; constructed by parseFilter.
final class FilterExpr {
    private FilterKind kind_;
    private CompareOp op_;
    private EdmProperty property_;
    private JSONValue literal_;
    private FilterExpr left_, right_;
    private this(FilterKind kind) { kind_ = kind; }
    FilterKind kind() const { return kind_; }
    CompareOp op() const { return op_; }
    EdmProperty property() const { return property_; }
    const(JSONValue) literal() const { return literal_; }
    const(FilterExpr) left() const { return left_; }
    const(FilterExpr) right() const { return right_; }
}
private bool integerType(string type) {
    return ["Edm.Byte","Edm.SByte","Edm.Int16","Edm.Int32","Edm.Int64"].canFind(type);
}
private void checkInteger(long v, string type) {
    switch (type) {
        case "Edm.Byte": enforce(v >= 0 && v <= 255, "Byte range"); break;
        case "Edm.SByte": enforce(v >= -128 && v <= 127, "SByte range"); break;
        case "Edm.Int16": enforce(v >= short.min && v <= short.max, "Int16 range"); break;
        case "Edm.Int32": enforce(v >= int.min && v <= int.max, "Int32 range"); break;
        default: break;
    }
}
private struct Parser {
    Token[] tokens;
    size_t pos;
    EdmEntity entity;
    bool takeWord(string s) {
        if (tokens[pos].kind == TokenKind.word && tokens[pos].text == s) { ++pos; return true; }
        return false;
    }
    Token take(TokenKind k) {
        enforce(tokens[pos].kind == k, "Unexpected filter token");
        return tokens[pos++];
    }
    FilterExpr binary(FilterKind k, FilterExpr a, FilterExpr b) {
        auto n = new FilterExpr(k); n.left_ = a; n.right_ = b; return n;
    }
    FilterExpr expression(size_t depth) {
        auto a = term(depth);
        while (takeWord("or")) a = binary(FilterKind.disjunction, a, term(depth));
        return a;
    }
    FilterExpr term(size_t depth) {
        auto a = unary(depth);
        while (takeWord("and")) a = binary(FilterKind.conjunction, a, unary(depth));
        return a;
    }
    FilterExpr unary(size_t depth) {
        enforce(depth < 16, "Filter nesting limit");
        if (takeWord("not")) {
            auto n = new FilterExpr(FilterKind.negation);
            n.left_ = unary(depth+1); return n;
        }
        if (tokens[pos].kind == TokenKind.open) {
            ++pos; auto n = expression(depth+1); take(TokenKind.close); return n;
        }
        auto name = take(TokenKind.word).text;
        EdmProperty p;
        bool found;
        foreach (candidate; entity.properties) if (candidate.name == name) { p = candidate; found = true; break; }
        enforce(found, "Unknown filter property");
        auto n = new FilterExpr(FilterKind.compare);
        n.property_ = p;
        switch (take(TokenKind.word).text) {
            case "eq": n.op_ = CompareOp.eq; break;
            case "ne": n.op_ = CompareOp.ne; break;
            case "gt": n.op_ = CompareOp.gt; break;
            case "ge": n.op_ = CompareOp.ge; break;
            case "lt": n.op_ = CompareOp.lt; break;
            case "le": n.op_ = CompareOp.le; break;
            default: enforce(false, "Unsupported comparison");
        }
        bool equality = n.op_ == CompareOp.eq || n.op_ == CompareOp.ne;
        enforce(integerType(p.type) || p.type == "Edm.String" || p.type == "Edm.Boolean", "Unsupported filter type");
        if (takeWord("null")) {
            enforce(equality, "Only equality supports null literal");
            n.literal_ = JSONValue(null);
        } else if (integerType(p.type)) {
            auto v = take(TokenKind.number).text.to!long;
            checkInteger(v, p.type); n.literal_ = JSONValue(v);
        } else if (p.type == "Edm.String") {
            n.literal_ = JSONValue(take(TokenKind.quoted).text);
        } else if (p.type == "Edm.Boolean") {
            enforce(equality, "Boolean ordering unsupported");
            if (takeWord("true")) n.literal_ = JSONValue(true);
            else { enforce(takeWord("false"), "Expected boolean"); n.literal_ = JSONValue(false); }
        }
        return n;
    }
}
FilterExpr parseFilter(string input, EdmEntity entity) {
    EdmModel m; m.entities ~= entity; m.validate();
    Parser p = Parser(lex(input), 0, entity);
    auto result = p.expression(0);
    p.take(TokenKind.end);
    return result;
}
private int comparison(T)(T a, T b) { return a < b ? -1 : a > b ? 1 : 0; }
private bool applyComparison(int c, CompareOp op) {
    final switch (op) {
        case CompareOp.eq: return c == 0;
        case CompareOp.ne: return c != 0;
        case CompareOp.gt: return c > 0;
        case CompareOp.ge: return c >= 0;
        case CompareOp.lt: return c < 0;
        case CompareOp.le: return c <= 0;
    }
}
// Restricted OData null semantics: null equals null; ordering with null
// is false except ge/le for two nulls. Null literals only support eq/ne.
bool matchesFilter(const FilterExpr n, const JSONValue row) {
    enforce(n !is null && row.type == JSONType.object, "Invalid filter or row");
    final switch (n.kind_) {
        case FilterKind.conjunction: return matchesFilter(n.left_, row) && matchesFilter(n.right_, row);
        case FilterKind.disjunction: return matchesFilter(n.left_, row) || matchesFilter(n.right_, row);
        case FilterKind.negation: return !matchesFilter(n.left_, row);
        case FilterKind.compare:
            auto v = n.property_.name in row.object;
            enforce(v !is null, "Missing filter property in row");
            auto lit = n.literal_;
            if (v.type == JSONType.null_) enforce(n.property_.nullable, "Unexpected null property");
            else if (integerType(n.property_.type)) {
                enforce(v.type == JSONType.integer, "Invalid integer property");
                checkInteger(v.integer, n.property_.type);
            } else if (n.property_.type == "Edm.String") enforce(v.type == JSONType.string, "Invalid string property");
            else enforce(v.type == JSONType.true_ || v.type == JSONType.false_, "Invalid boolean property");
            if (v.type == JSONType.null_ || lit.type == JSONType.null_) {
                bool both = v.type == JSONType.null_ && lit.type == JSONType.null_;
                if (n.op_ == CompareOp.eq) return both;
                if (n.op_ == CompareOp.ne) return !both;
                return both && (n.op_ == CompareOp.ge || n.op_ == CompareOp.le);
            }
            if (integerType(n.property_.type)) return applyComparison(comparison(v.integer, lit.integer), n.op_);
            if (n.property_.type == "Edm.String") return applyComparison(comparison(v.str, lit.str), n.op_);
            return applyComparison(v.type == lit.type ? 0 : 1, n.op_);
    }
}
unittest {
    EdmEntity e = EdmEntity("Product", "Products", [
        EdmProperty("ID", "Edm.Int32", true),
        EdmProperty("Name", "Edm.String", false, true),
        EdmProperty("Active", "Edm.Boolean")]);
    auto row = parseJSON(`{"ID":7,"Name":"O'Neil","Active":true}`);
    assert(matchesFilter(parseFilter("ID gt 3 and Name eq 'O''Neil'", e), row));
    assert(matchesFilter(parseFilter("ID eq 7 or ID eq 9 and Active eq false", e), row));
    assert(!matchesFilter(parseFilter("not (ID eq 7 or ID eq 9)", e), row));
    assert(matchesFilter(parseFilter("Name eq null", e), parseJSON(`{"Name":null}`)));
    assertThrown(parseFilter("Secret eq 1", e));
    assertThrown(parseFilter("ID eq '7'", e));
    assertThrown(parseFilter("ID eq 2147483648", e));
    assertThrown(parseFilter("ID eq 7 trailing", e));
    assertThrown(parseFilter("Name eq 'unterminated", e));
    assertThrown(parseFilter("Active gt true", e));
    assertThrown(matchesFilter(parseFilter("ID eq 7", e), parseJSON(`{}`)));
}
