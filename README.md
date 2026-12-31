# vibe-odata 0.1.0 – experimental scaffold

DUB library for OData 4.0 client and experimental CRUD server, targeting vibe-d 0.10.7 through 0.10.x. Not a conformant or production-ready implementation. GitHub Actions runs build, unit and HTTP smoke tests.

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

## EDM and generated metadata (experimental)

The demo now uses `@ODataEntity`, `@ODataProperty`, `@ODataKey` and `describeEntity!T()` on D structs. `generateCsdl(model)` produces OData 4.0 XML; `encodeEntity(value)` serializes explicitly annotated fields only. Supported types are a subset of primitive scalar types. Model validation checks identifiers, duplicate names, key requirements and string length facets. Runtime payload length validation, navigation, nullable D field mappings and CRUD are not yet implemented. Existing raw XML constructor remains supported. The preceding baseline description of supplied CSDL includes generated CSDL passed through that constructor.

## CSDL parsing (restricted profile)

`parseCsdl(xml)` reads the generator's OData 4.0 XML profile into `EdmModel`. One schema and container, one set per entity type, primitive properties, composite keys, Nullable and positive MaxLength are supported. Unknown elements/attributes, alternate namespace prefixes, annotations, navigation, external references, DTDs and entity references are rejected. Input is limited to 2 MiB, 16 nesting levels and 20,000 elements. Not a general XML parser or SAP metadata compatibility guarantee. Round-trip and negative unit tests are included.

## Query filters (experimental, standalone)

`parseFilter(text, entity)` returns a typed AST; `matchesFilter(ast, row)` evaluates it on a JSON object. Supports property-to-literal comparisons for strings, booleans and signed integer representations (including Edm.Byte), parentheses and `not`, `and`, `or`, escaped apostrophes and equality with null. Limits: 4096 input bytes, 256 tokens, 16 nested unary/parenthesis levels. String ordering is D string ordering, not locale-aware. Missing or invalid accessed row properties are errors. No HTTP integration, functions, navigation, floating-point filters, SQL translation or bare boolean properties yet. Use with trusted EDM and provider data.

## Query plans (standalone)

`buildQueryPlan(query, entity)` validates filter, select, orderby and paging; `executeQuery(plan, rows)` filters, sorts, counts before paging and projects after paging. Default top 100, maximum 1000 (configurable up to 10000). Entity keys are appended as sort tie breakers; unique keys are a provider responsibility. Null sorts first ascending, last descending. QueryProvider is an extension interface. No HTTP wiring, nextLink generation, SQL execution or full row validation yet. Input rows must be trusted provider data.

## HTTP query integration

Use `new ODataService(publicRoot, model)` to enable EDM-validated collection queries for registered entity sets. The raw XML constructor retains legacy behavior. Supports filter, select, orderby, top (maximum 1000), skip, count and default-page nextLink with preserved query options. Invalid query expressions return 400, listed unsupported options 501, provider errors 500 without exception details. The current HTTP adapter uses in-memory execution over a single provider snapshot; database pushdown and complete query-option validation remain future work.

## Entity stores (standalone, experimental)

`MemoryEntityStore` implements `EntityStore` and the existing read-only `EntityProvider`. Keys are JSON objects, including composite keys; payloads are validated against the scalar EDM profile. Create, get, replace, patch and remove operate on detached JSON values. Updates/deletes require an exact ETag or explicit wildcard `*`; missing preconditions and stale tags are rejected. The store is single-thread-only, nonpersistent and not transactional across calls. No HTTP write routes, authorization or tenant isolation yet. PUT requires all nonnullable properties; PATCH rejects key fields.

## Experimental HTTP CRUD

Register a store with `service.addStore("Products", store)` on an EDM-based service. Collection POST and keyed GET/PUT/PATCH/DELETE are routed to the store. Key syntax supports positional scalar and named composite keys. Writes require JSON and explicit Content-Length up to 1 MiB; chunked bodies, Prefer, conditional GET, upsert and authorization are not supported. PUT/PATCH/DELETE require If-Match. POST returns Location and ETag, keyed reads and updates return ETag. Demo data is volatile and single-thread-only; do not expose it to untrusted networks. Key parser tests are included; live HTTP integration remains to be verified.

## HTTP smoke tests

After building the demo, run `python3 tests/http_smoke.py examples/demo/odata-demo` from the repository root with port 8080 free. The script starts and terminates the real demo, checks metadata, collection queries, CRUD, ETags, error responses and a composite-key entity set. GitHub Actions executes the same suite. This is a restricted-profile smoke test, not OData conformance certification.

## Typed client (experimental)

Import `vibe.odata` and use `client.entitySet!Product().filter("ID gt 0").orderBy("Name").top(10).count().execute()`. Returns TypedPage with typed values, optional payload ETags, count and nextLink. Annotated scalar properties must all be present and non-null; extra properties are ignored. Integer overflow and incorrect JSON types are rejected. Typed get/create require a representation response; patch/remove require explicit If-Match. Query expressions remain strings; no partial projection, nullable mapping, automatic nextLink following, HTTP-header ETag extraction or SAP compatibility guarantee. Existing raw client remains available.

## Dlang code generation (experimental)

`generateDlang(model, moduleName)` emits deterministic annotated structs for the supported non-nullable scalar EDM profile. Names are prefixed with Entity_ and field_ to avoid D reserved words; original wire property and set names are preserved by UDAs. Generated struct names differ from remote entity type names. Unsupported nullable fields fail explicitly. Run the example CLI with a local CSDL file: `cd examples/codegen && dub run --compiler=ldc2 -- metadata.xml output.d`. The output module is generated.odata. CI generates, compiles and exercises a fixture with reserved D names. Full SAP CSDL support remains out of scope.

## Operation registry (experimental, standalone)

Register unbound named action/function definitions and D delegates with `OperationRegistry.add`, then dispatch using `invoke(name, kind, args)`. Scalar parameters and results are checked against EDM types; all declared arguments must be supplied, including explicit null for nullable parameters. No overloads, parameter facets, HTTP exposure or CSDL operation metadata yet. Register during startup; use on a single thread. Functions must be side-effect-free by application contract, not enforced by the delegate type. Handler side effects are not rolled back if result validation fails. Authentication, authorization and transactions must be supplied before exposing operations to untrusted clients.

## Operation metadata (standalone)

`generateCsdl(model, registry.definitions())` emits unbound Action and Function definitions and matching container imports. Registry definitions are sorted by name and detached from registry storage. Import names must not conflict with entity sets or other operations. Existing `generateCsdl(model)` is unchanged. This overload is not yet wired to HTTP operation routes; the restricted CSDL parser rejects operation metadata. Do not advertise operations on a live service until matching routes and authorization are supplied.

## HTTP operations (experimental)

Register operations using `service.addOperation(definition, handler)` before mounting an EDM-based service. Metadata and routes are generated together at mount time. Unbound actions use POST with bounded JSON bodies; functions use GET with named scalar literals. Void actions return 204. Overlapping route-name prefixes are rejected conservatively. No bound operations, aliases, authorization, transactions or general OData function expression support. Do not expose to untrusted clients. Registration is frozen after mount.

## Operation client (experimental)

Use `client.invokeFunction!bool("CheckAvailability", ["ID": JSONValue(1)])` and `client.invokeAction("ReleaseOrder", ["ID": JSONValue(1)])` from a vibe.d task. Untyped calls return JSONValue, void actions return null. Typed calls strictly decode primitive result values. Function arguments are escaped and ordered deterministically; action bodies are bounded. No metadata-driven client validation, bound operations, aliases, retries or transactions. CI runs a D client against the demo server alongside the Python HTTP suite.

## Transaction abstraction (experimental)

`TransactionProvider.begin()` returns a provider-owned `Transaction` with `commit()` and `rollback()`. `inTransaction(provider, work)` commits after successful work and attempts rollback on callback or commit exceptions; `TransactionFailure` retains both original and rollback errors. A failed commit can have an ambiguous outcome; this interface does not guarantee atomicity by itself. Callbacks must use enlisted resources only and must not independently finalize the transaction or perform irreversible external effects. No concrete transactional store, HTTP batch endpoint, distributed transactions or crash recovery yet. Fatal D Errors are outside the exception recovery contract.

## Transactional memory provider (experimental)

`TransactionalMemoryStore` owns committed data; `beginEntity()` returns a transaction-local EntityStore snapshot preserving ETags. Commit replaces the committed snapshot only when its generation is unchanged. Concurrent logical transactions conflict conservatively even for disjoint writes. Rollback discards all local changes. Single-thread reference implementation, one entity set per provider, no durability, no multi-store atomicity, no HTTP wiring. Full snapshot copying costs O(n) per transaction.

## Multi-entity transactions (experimental)

`TransactionalMemoryContainer(model)` owns all modeled entity sets. `beginEntities()` provides guarded `entities(name)` handles implementing EntityStore. Commit publishes all snapshots together, with a single optimistic generation check; rollback discards all local changes. Handles cannot be used after transaction closure. Conflicts are conservative even across disjoint sets. No foreign-key validation, durability, thread safety or HTTP batch wiring. Full snapshot copying is intended for small reference/test workloads.

## Atomic changeset executor (experimental)

`executeChangeSet(provider, operations, handler)` runs up to 100 named CRUD operations in one transaction. Success results are published only after commit; a rejected operation causes rollback and returns its ID and status without provisional successes. Commit/rollback failures propagate, rather than pretending the transaction outcome is known. The adapter must use enlisted resources only. No HTTP $batch parsing, Content-ID references, dependency resolution, actions or multipart serialization yet. The multi-entity memory container is used in regression tests.

## Batch CRUD dispatcher (experimental)

`executeCrudChangeSet(container, operations)` maps create, replace, patch and remove to transaction-local entity stores. The provider-neutral overload accepts a TransactionStoreResolver, which must resolve only enlisted resources. Create returns 201, updates 200 and delete 204. Existing store validation and ETag checks apply. No HTTP transport, Content-ID references, action execution or multipart parsing yet.

## Multipart batch parser (experimental)

`parseMultipartBatch(body, contentType)` parses a restricted CRLF multipart/mixed profile with binary application/http parts and one nested changeset level. Limits: 4 MiB total, 200 MIME parts, 1 MiB per HTTP leaf, 8 KiB headers, 32 headers per part. Duplicate headers, malformed delimiters and unsupported transfer encodings are rejected. No preamble, epilogue, folded headers or arbitrary MIME parameters. Embedded HTTP messages remain opaque strings: this parser does not validate or execute HTTP requests, resolve Content-ID references or expose a batch endpoint.

## Embedded changeset requests (experimental)

`parseChangeSet(part, model)` converts MIME children to validated CRUD operations. Only service-relative entity set names and parenthesized keys are accepted; no absolute URLs, query strings, navigation, Content-ID references, GET or action requests. Numeric Content-ID values are mapped to internal `id_` identifiers. Embedded headers are allowlisted; transfer encoding, duplicate headers and mismatched Content-Length are rejected. MIME framing defines the body when Content-Length is absent. No HTTP forwarding or execution. JSON bodies require application/json. Full batch interoperability remains pending.

## Content-ID references (experimental)

`executeReferencedChangeSet(container, part, model)` supports exact service-relative `$Content-ID` targets referring to an earlier successful create in the same changeset. Keys are formatted from returned entity data. Unknown, forward and duplicate IDs are rejected; provisional references and results are discarded on rollback. No navigation suffixes, references in JSON bodies, cross-changeset references or HTTP endpoint yet. Commit/rollback failures propagate. Existing parseChangeRequest and executeCrudChangeSet APIs remain available.
