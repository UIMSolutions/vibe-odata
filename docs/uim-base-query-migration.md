# UIM Base OData client query migration

Source: [uim-base main 8ac97beb](https://github.com/UIMSolutions/uim-base/blob/8ac97beb1ffd88886f2afb9b337d7cfd2685ac96/odata/source/uim/odata/query.d).
Original legacy source attribution: Copyright © 2018–2026 Ozan Nurettin Süel,
Apache-2.0. This is a new extension of vibe-odata's existing Query and typed
client, not a copied query class or alternate protocol stack.

| Legacy module/API | Current disposition |
| --- | --- |
| ODataQueryBuilder filter/orderBy/top/skip/select/expand/count | Existing Query fields and TypedEntitySet where supported. Use native arrays and join for lists; no second builder. |
| ODataQueryBuilder search/customParam | Migrated to Query.search/customOptions and typed search/customOption; remote-service forwarding only. |
| ODataClient get/create/update/delete/metadata | Existing vibe.odata.ODataClient, explicit path and JSON contracts; use formatEntityKey for typed keys and If-Match for typed writes. |
| ODataEntity | Existing std.json payloads and annotated typed entities, EDM-aware key/store contracts; no duplicate mutable stringly entity class. |
| ODataFilter | Existing EDM-aware parser for supported comparisons, conjunction, disjunction and negation. Raw remote expressions can be passed explicitly. Legacy functions/lambda builders, full OData grammar and full source equivalence are not claimed. |
| ODataException hierarchy/package/examples | Existing ODataError/explicit validation, typed client and documented demo. Source imports and callers must migrate; no compatibility alias or duplicate dependency. |

Example (the remote service must support the options):

```d
import vibe.odata;

Query q;
q.search = "gear AND motor";
q.top = 10;
q.customOptions["lang"] = "de";
// client.list("Products", q) -> remote service request.
assert(q.encode() == "?$search=gear%20AND%20motor&$top=10&lang=de");
```

Typed client: `client.entitySet!Product().search("gear").customOption("lang", "de")`.
Typed query branching keeps its existing copy semantics by copying the custom
options map before adding or replacing a value. Direct Query struct copies
retain native D associative-array sharing semantics. Custom names use the existing
ASCII identifier grammar; reserved system/alias prefixes and URI delimiters are
rejected rather than creating duplicate or injected parameters. At most 32
custom options, names at most 128 bytes, values and search at most 4096 bytes
each. Standard options have deterministic order; custom names sort by name.
Values are encoded using the existing percentEncode (not concatenated
unescaped). Empty custom values are explicit. top/skip -1 remain unspecified;
other negative paging values are rejected.

Search is a raw remote expression, not a validated or safely composed filter.
The local query planner explicitly rejects both search and custom options;
this change does not add server-side search, a custom option interpreter or
new HTTP routing. The existing HTTP server's unsupported system-option handling
remains unchanged. No claim of full OData V4/SAP compliance. Client timeouts,
arbitrary headers, filter lambda/functions and downstream compatibility require
separate review; no legacy transport implementation is copied.

Regression tests cover encoding, deterministic ordering, search, zero paging,
reserved/injection-like names, bounds, typed copy-on-write and explicit local
planner rejection. Existing LDC CI runs build, tests and HTTP/codegen checks.
No Base deletion or Framework dependency/pin changes.
