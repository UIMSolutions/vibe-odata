# vibe-odata 0.1.0 – experimental scaffold

DUB library for OData 4.0 client and read-only server, targeting vibe-d 0.10.7 through 0.10.x. Not a conformant or production-ready implementation. No compiler or dependency download was available when generated; build and tests are unverified.

## Run

    dub test --compiler=ldc2
    cd examples/demo
    dub run --compiler=ldc2

    curl 'http://localhost:8080/odata/'
    curl 'http://localhost:8080/odata/$metadata'
    curl 'http://localhost:8080/odata/Products?$top=1&$count=true'

Client example (inside a vibe.d application task):

```d
import vibe.odata;
auto client = new ODataClient("http://localhost:8080/odata");
Query q;
q.top = 10;
q.count = true;
auto page = client.list("Products", q);
```

Client supports raw metadata, service discovery, JSON collections and generic GET/POST/PATCH/DELETE, authorization header and If-Match. Query builder forwards filter/select/orderby/expand to remote services; it does not parse expressions. nextLink is exposed, not automatically followed. Use trusted service roots and paths; do not pass arbitrary external paths. SAP CSRF handling, OAuth refresh, retries, response limits and typed mapping are not implemented. Server supports service document, supplied CSDL, collection reads, top/skip/count and default paging. Provider must return a stable ordered snapshot; in-memory paging is for demos only. Server write operations, key lookup, navigation, filter AST, capability annotations, authentication, comprehensive request validation and batch are future work. Do not expose demo to untrusted networks.

Normative reference: https://docs.oasis-open.org/odata/odata/v4.0/odata-v4.0-part1-protocol.html
