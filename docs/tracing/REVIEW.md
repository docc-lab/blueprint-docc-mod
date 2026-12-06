# Tracing code: review notes

Tomislav-RetCtx: a full read of the tracing code on branch `code-review` on 2026-10-19 (HEAD
`7abfa16e`, plus the user's uncommitted review comments in `plugins/opentelemetry/ir_ot_server.go`
and `runtime/plugins/otelcol/sb_processor.go`). It records what the code guarantees, what a
line-by-line reviewer should check, and what was found. `README.md` in this directory is the map
of the files; `BUG_REPORT.md` lists the findings with severities (referenced here as F-nn). The
interceptor project's journal, `utils/grpc_interceptors/README.md`, is the dated log of how the
October 2026 code came to be and of every measurement.

Contents:

1. [Scope, method, verification](#1-scope-method-verification)
2. [Branches and recent work](#2-branches-and-recent-work)
3. [Hook order: who runs when](#3-hook-order-who-runs-when)
4. [Contracts a reviewer should hold the code to](#4-contracts-a-reviewer-should-hold-the-code-to)
5. [Concurrency and lifetimes](#5-concurrency-and-lifetimes)
6. [Review notes by area](#6-review-notes-by-area)
7. [Legacy paths and dead code](#7-legacy-paths-and-dead-code)
8. [Tests](#8-tests)
9. [What this pass changed](#9-what-this-pass-changed)
10. [Suggested follow-ups](#10-suggested-follow-ups)

---

## 1. Scope, method, verification

Read in full (about 14,800 hand-written lines in use, in the order of README section 11): the
tracing parts of `runtime/core/backend`; all of `runtime/plugins/otelcol`, `bloom`,
`opentelemetry/interceptors`, `httpmiddleware`; `plugins/opentelemetry`, the interceptor and
middleware hooks in `plugins/grpc`, `plugins/http`, `plugins/golang`; `plugins/otelcol`; the DSB
wiring specs and the trace-pressure service. The four processors no script selects (`eb`, `rc`,
`priority`, `realtime`) were skimmed for package-level side effects only (there are none; all
`init` functions and package variables are listed in section 5).

Also read: the whole journal of the interceptor work and the previous sessions' transcript for
October 13-16, so that the notes reflect the decisions taken there (trace data stays in gRPC
metadata; the OTel SDK is not replaced; optimizations go into our own code only).

Verification on 2026-10-19, before and after this pass's comment edits (`go 1.23.6` toolchain,
`grpc v1.72.1`, `otel v1.36.0`):

| command | result |
|---|---|
| `cd runtime && go vet ./core/backend/ ./plugins/otelcol/ ./plugins/opentelemetry/interceptors/ ./plugins/bloom/ ./plugins/httpmiddleware/` | clean |
| `cd plugins && go vet ./opentelemetry/ ./grpc/... ./http/... ./otelcol/ ./golang/...` | clean |
| `cd runtime && go test -race -count=1 ./core/backend/ ./plugins/otelcol/ ./plugins/opentelemetry/interceptors/ ./plugins/bloom/` | all pass |
| `cd plugins && go test -count=1 ./opentelemetry/` | `TestGeneratedReverseCheckpointWrappers` fails: stale fixture, F-11 (pre-existing at `d0f40602`) |
| `gofmt -l` over the edited packages | clean |

## 2. Branches and recent work

| branch | head | what it is |
|---|---|---|
| `retctx-reject-impl` | `d0f40602` | the September 2026 campaign code (paper deadline 2026-09-25); base of everything below |
| `retctx-grpc-interceptors` | `8d343578` pushed; fast-forwarded locally on 2026-10-19 to `perf-own-code` (items 1-8), not pushed | October 13-15: gRPC interceptors and HTTP middleware replace the generated wrappers; compact carrier, Huffman-proof header text, raw `_br` and raw reverse context in the process, stream workers, the measurement harness |
| `code-review` | `7abfa16e` (local) | `retctx-grpc-interceptors` plus `docs/tracing/README.md`; the user's line-by-line comments live here (uncommitted) |
| `perf-own-code` | local, worktree `/users/tomislav/blueprint-perf` | October 16: items 1-7 of the own-code inefficiency list (SB OnStart split, inherited tail as bytes, no Lehmer allocations, RT_SAMPLE read once, lazy fingerprints, child count from the caller, `_rc` and rejection beside the span): SB +2.6% peak throughput, PB +0.8%, traces unchanged; also fixes F-02. October 19: item 8 as option B (`runtime/plugins/otelcol/otlp_wire.go`): the four live processors write the OTLP export bytes directly and send them over a plain gRPC connection, bytes identical to the old object trees (20,000-span test); traces validated 2000/2000 for every kind; peak throughput SB +1.1%, PB +1.1%, vanilla even (both orders). October 20: profiled (CPU areas and allocations per request, old vs new; `utils/grpc_interceptors/README.md`, "Profiles of the direct OTLP export"): the saving is the object trees and their marshal; the profiles exposed and then verified the fixes of the flush path (a bounded free list for the batch buffers, since a `sync.Pool` is emptied by the GC between two flushes; an interned scope on a 48-byte buffer entry and an in-place stable sort instead of per-scope copies; the scope lookup as a scan): PB -13 KB of allocation per request (-5.8%), GC -85 us per request; vanilla -10 KB. Item 10 (other frame sizes) deferred. October 29 (user: one key/value per set of bridge data): a bridge span exports exactly one attribute: `_br` = uvarint(len(rc)) || rc || payload (the reverse context raw, folded in; no `_rc` beside it), `_d` = depth (PB/CGPB ordinary), `_o` = ordinal || depth (SB ordinary); readers updated (`utils/retctx_wire.py`, tests), verified on recorded PB and SB runs (`utils/grpc_interceptors/README.md`, "one bridge attribute per span") |

What changed in the interceptor project, in one paragraph: the gRPC plugin can install unary
interceptors and the HTTP plugin middleware; `opentelemetry.InstrumentGRPC` / `InstrumentHTTP`
register tracing interceptors from the runtime package `interceptors`, which reproduce the four
wrapper templates with one server and one client implementation plus a per-kind variant table.
Validation was end to end against the wrapper builds (vanilla and PB identical trace for trace,
CGPB/SB identical up to the start-ordinal race of concurrent siblings). Final numbers (journal,
2026-10-14/15): interceptors beat wrappers by +0.6% (v), +1.0% (PB), +1.5% (SB), +1.0% (CGPB) peak
throughput, with 0.6-1.0% less CPU per request for the bridges.

## 3. Hook order: who runs when

One hop, service A calling service B, interceptor mode, bridge kind with `REVERSE_TRUSS=on`. The
goroutine column matters for the concurrency notes in section 5.

| # | where | goroutine | what happens | code |
|---|---|---|---|---|
| 1 | A, client interceptor | A's request goroutine (or a fan-out goroutine of A's service) | `prepare`: copy baggage from ctx, take child ordinal `n = childCount+1`, put `"seqNum"=n` on ctx and `__seq=n` in the baggage | `interceptors/client.go` |
| 2 | A, SDK | same | `tracer.Start`: sampler; processor `OnStart` reads `parent.Value("seqNum")`, the parent baggage `_br`, builds this span's window / structural state, stores the wire entry (`bridgeWires.store`); the reverse wrapper's `OnStart` copies depth and scheduling into `w.rev` | `checkpoint_window.go`, `sb_processor.go`, `reverse_checkpoint.go` |
| 3 | A, client interceptor | same | `carrierFor`: `mergeSpanBaggage` (the wire entry's `prop` becomes baggage `_br`; `__bag.` attributes only when the tracer says the SDK writes them), `encodeCarrier`, header `bp-trace-ctx` | `client.go`, `carrier.go`, `header.go` |
| 4 | B, server interceptor | gRPC server goroutine (a stream worker) | `prepare`: decode carrier (unsampled form: pass through with no span); remote parent on ctx; `requestState` holds the baggage and `seqNum` | `server.go` |
| 5 | B, SDK | same | `tracer.Start`: processor `OnStart` as in 2, with `parent.Value("seqNum")` = A's ordinal; CGPB/SB use it for the hash array and the start ordinal | |
| 6 | B, server interceptor | same | `setup`: merge span baggage into the request's map in place; `state.started = true` (from now on ctx answers `childCount`, `endEvents`, `childrenMutex`, the RetMerge key) | `server.go` |
| 7 | B, service | same, plus any goroutines the service starts | the service runs; its own calls repeat 1-11 one level down, each client call incrementing B's `childCount`, SB clients appending their ordinal to `endEvents` when they return | |
| 8 | B, server interceptor | same | `finish`: `RecordError`; `hasChildren` / `childCount` attribute; SB `remEndEvents` (raw bytes, in-process only); then step 9 | `server.go` |
| 9 | B, reverse wrapper | same | `serverRetCtx`: `MergedChildren` (fan-in accumulator) then `PrepareCheckpoint(span, returned)`: route returned trusses by policy (consume into `_rc` or forward), leaf rejection (`RT_LEAF_REJECT`), `state.carried`; result goes to the trailer `bp-ret-ctx` only if the call succeeded | `reverse_checkpoint.go`, `reversetruss.go`, `reverse_policy.go` |
| 10 | B, SDK | same | deferred `span.End`: SB `OnEnd` reads `remEndEvents` and queues the delayed end events; every bridge `OnEnd` takes the wire entry, classifies (`pathCheckpoint` / `structuralCheckpoint`), builds the Span proto with `_br` or `_o`/`_d` from the wire entry, appends to the HP or LP buffer; the reverse wrapper's `OnEnd` drops its table entry | `*_processor.go`, `wire_state.go` |
| 11 | A, client interceptor | A's goroutine from 1 | `invokeWithTrailer` returns: `retCtxFromTrailer`, `finishClientRetCtx` = `PrepareCheckpoint` on the client span (the client span can also take trusses over) then `AddToMerge` into A's accumulator; `finish`: SB end event; deferred `span.End` (client span `OnEnd` as in 10) | `client.go` |
| 12 | every process | the processor's ticker goroutine, one goroutine per batch | every 100 ms: swap buffers, group by scope, chunk at 512, `UploadTraces` with `bridges-priority: hp|lp`; refused batches: census (`recordRefused`), optional one-shot retry (`sdkRetry`) | `*_processor.go`, `refused_ids.go`, `sdk_retry.go` |

In wrapper mode the same steps run in the generated wrapper methods (templates in
`plugins/opentelemetry/ir_ot_*.go`), with the carrier as the JSON `traceCtx` argument and the
reverse context as the `retCtx` return value (text, `RetCtxText` / `RetCtxFromText`). HTTP
middleware: steps 8-9 run when the handler starts its response (`http_server.go`,
`tracedResponse.finish`), and the client span ends when the generated client closes the body.

## 4. Contracts a reviewer should hold the code to

### 4.1 Context keys (the instrumentation <-> SDK interface)

Both the wrappers and the interceptors put the same values under the same keys, so the span
processors cannot tell them apart and an HTTP service with middleware (or wrappers) can call
interceptor-traced gRPC services.

| key | type | set by | read by | lifetime |
|---|---|---|---|---|
| `backend.baggageKey{}` (unexported; `IsBaggageKey`) | `map[string]string` | server side before the span starts (`requestState.baggage`; wrappers `SetBaggageInContext`); client side copies it | processors' `OnStart` (`_br`), client side (`copyBaggage`) | the request; the map is mutated in place only in `setup` before the service runs |
| `"seqNum"` | `int` | server side from `__seq` before the span starts; client side from `childCount` before its span starts | `onStartCheckpointWindow` (CGPB HA), SB `OnStart` (ordinal) | until the next client layer shadows it |
| `"childCount"` | `*atomic.Uint64` | server side after the span started (bridges only) | client side `prepare` (`Add(1)`), server `finish` | the request |
| `"endEvents"`, `"childrenMutex"` | `*[]int`, `*sync.Mutex` | server side after the span started (SB only) | client `finish` (append under the mutex), SB `OnStart` (copy under the mutex), server `finish` | the request |
| `backend.retMergeKey{}` (`IsRetMergeKey`) | `*backend.RetMerge` | server side after the span started (`WithRetMerge` in wrappers; `requestState.merge`) | `AddToMerge` (client side), `MergedChildren` (server `finish`) | the request |
| OTel span context | | `tracer.Start` | everything below | |

`requestState.Value` (`server.go`) answers the first five keys from one context layer; the
keys that the wrappers only add after the span started are answered only once `started` is set,
so the processors see at span start exactly what they saw with wrappers.

### 4.2 Baggage and attribute keys

| key | kind | written by | read by | exported? |
|---|---|---|---|---|
| baggage `_br` | raw packed bytes in a Go string (`propBR`) | the wire entry's `prop` via `backend.AppendSpanBaggage` (range mode, SB); `__bag._br` text in legacy fixed mode | next span's `OnStart` (`parsePropBR` / `decodeBR`) | travels in the carrier (compact: as bytes; JSON: base64 in `baggage_bin`) |
| baggage `__seq` | decimal text | client side (bridges) | server side -> `"seqNum"` | carrier only |
| baggage `__rt_depth` | | nobody (F-06) | `reverse_checkpoint.go` for vanilla | |
| baggage `prio` | | legacy fixed mode only, as a side effect of `__bag.prio` | nobody | carrier only |
| attribute `__bag.<k>` / `__bagdel.<k>` | any | a processor's `OnStart` (legacy fixed mode: `__bag._br`, `__bag.prio`); application code (`__bag.force_lp`) | `mergeSpanBaggage` turns them into baggage right after span start; export strips every `__bag.*` | never |
| attribute `__bag.rev*` | | `__bag.rev_rejected` by leaf rejection; `__bag.rev`, `__bag.rev_in` no longer written | `pathCheckpoint` (rejected); `IsReverseBaggageKey` keeps the family out of baggage and export | never |
| attribute `hasChildren` (PB) / `childCount` (CGPB, SB) / `eventCount` (older) | bool / int | server `finish` after the service returned | `spanHasChildrenIn` (leaf classification, leaf rejection) | stripped by the bridges' `convertAttributes`; vanilla exports whatever it gets |
| attribute `remEndEvents` | raw bytes in a string | server `finish` (SB) | SB `OnEnd` -> delayed end events | stripped |
| attribute `_rc` | `RetCtxText` of the consumed trusses | `PrepareCheckpoint` | `pathCheckpoint` (presence => HP); analysis | vanilla only since 2026-10-29: a bridge span keeps the reverse context raw in its wire entry and exports it inside `_br` |
| attribute `_br`, `_d`, `_o` | bytes | range mode: never on the span, added at export from the wire entry (`appendBridgeWireBytes`); legacy: text attributes folded the same way (`legacyBridgeBytes`) | the collector / reconstruction | exactly one per bridge span (2026-10-29): `_br` = uvarint(len(rc)) \|\| rc \|\| payload iff HP; `_d` = depth (PB/CGPB) or `_o` = ordinal \|\| depth (SB) iff LP |
| attribute `padding` | string | `OnStart` when `SPAN_PADDING_BYTES` is set (vanilla, SB) | nobody | yes (on purpose) |

### 4.3 Ordering invariants

These are the places where moving a line changes behaviour; each is relied on somewhere else.

1. `"seqNum"` (and the parent baggage) must be on the context **before** `tracer.Start`: the
   processor's `OnStart` reads them from the parent context and has no later chance. The server
   side does this in `prepare`; the client side in `prepare` (`context.WithValue`) before `Start`.
2. `mergeSpanBaggage` must run right after `tracer.Start` and before the service (server) or the
   call (client): the wire entry exists from `OnStart`, and only the SDK can have written `__bag.`
   attributes by then, which is what lets the tracer's `StartAttributeBaggage()` answer skip the
   attribute read. If application code ever wrote `__bag.` attributes that are meant to propagate,
   they would have to be written in `OnStart` (a processor) or the gate must stay off.
3. Child attributes (`hasChildren` / `childCount` / `remEndEvents`) must be set **before**
   `PrepareCheckpoint`: leaf rejection (`reverse_checkpoint.go:391`) decides "is a leaf" from them.
   The interceptors do this in `finish` (step 8 then 9); the wrapper templates in the same order;
   the HTTP server middleware runs both when the response starts, i.e. after the handler returned.
4. `PrepareCheckpoint` must run while the span is recording and **before** `span.End`
   (`defer` in the same function): it writes `_rc` and `__bag.rev_rejected`, which `OnEnd`
   classifies on. It is idempotent per span (`state.prepared`, returns `carried` again).
5. The wire entry is stored at `OnStart` and **taken** (deleted) at the bridge's `OnEnd`;
   `PrepareCheckpoint` and the span-baggage source must not run after `End`. A span that never
   ends leaks its entry (section 5).
6. The client side decides sampled/unsampled from the **parent** span context before starting a
   span (`unsampledParent`); the server side from the carrier's form. An unsampled hop carries
   only the IDs and runs none of the steps, so everything downstream stays unsampled.
7. The reverse context is returned **only on success** (gRPC trailer / HTTP header set only when
   `err == nil` / status < 300), to match the wrappers (F-07 discusses the consequence).
8. `SBExportInterval` is the same for the HP and LP buffers, and HP chunks are dispatched before LP
   chunks in a tick, so the collector sees HP first on average; the admission signal is the
   `bridges-priority` header, the stored checkpoint signal is the presence of `_br`.

### 4.4 Wire formats

| what | where defined | layout |
|---|---|---|
| compact carrier (interceptors, header `bp-trace-ctx`) | `interceptors/carrier.go` | `0x01 | traceID(16) | spanID(8) | flags(1) | uvarint len, trace state | uvarint n, n x (uvarint len, key, uvarint len, value)`; unsampled: `0x00 | traceID | spanID`; written with `headerEncoding` (base64 over `headerAlphabet`, `header.go`) |
| JSON carrier (wrappers, `traceCtx` argument) | `backend/carrier_json.go`, `trace.go` | `{"baggage":{...}[,"baggage_bin":{...}],"trace_ctx":{"TraceID":"..","SpanID":"..","TraceFlags":"..","TraceState":"..","Remote":..}}`; non-UTF-8 values base64 in `baggage_bin`; unsampled: `U:<traceid hex><spanid hex>` |
| `_br`, PB/CGPB range mode | `checkpoint_window.go` | baggage: `ttl(1) ||` payload; payload: `uvarint depth | ckpt(8) | byte(distance-1) | bloom[geometry(distance)] | HA` (PB: no HA); HA entries `parent spanID(8) | uvarint depth` |
| `_br`, SB | `structural_truss.go` (header comment) | same core with `uvarint len(HA) | HA`, then `uvarint n | n x (uvarint ordinal | endGroup(bound ordinal-1))`, then `uvarint m | m x (traceID(16) | parent(8) | uvarint k | endGroup(bound k))`; endGroup: `uvarint(count<<1 | lehmer)` then bitmap + mixed-radix Lehmer words, or count plain varints |
| `_br`, legacy fixed mode | `pack.go` | PB: `uvarint depth | ckpt(8) | bloom`; CGPB: `... | bloom(fixed width) | HA`; as text (`encodeBR`, base64url) in `__bag._br` and in the `_br` attribute |
| reverse context (in-process, trailer `bp-ret-ctx`, HTTP header `Bp-Ret-Ctx`) | `backend/reversetruss_packed.go` | `0x01 || records`, record `tag | uvarint len | [ttl] | spanID(8) | uvarint depth | truss`; tag low 3 bits = kind (1 pb, 2 cgpb, 3 sb, 4 v), bit 3 = TTL present; text where text is needed: `RetCtxText` (base64url) for the wrappers' field and the `_rc` attribute; header text via `headerEncoding` |
| legacy reverse envelope | `backend/reversetruss.go` | JSON (`trussData`) in base64 std; only `BuildRetCtx` produces it; decoders accept it |
| delayed end-event summary (`remEndEvents`) | `interceptors/server.go`, SB template | `uvarint children | uvarint count | count x uvarint ordinal` (end order, last end dropped) |
| census record | `refused_ids.go` | `traceID(16) | flags(1)` (1 = HP refused, 2 = any refused) |

### 4.5 Modes and switches that change the code path

* **Wrappers vs interceptors**: build-time `OT_GRPC_MODE=wrapper` makes `InstrumentGRPC` /
  `InstrumentHTTP` call `Instrument`. Same processors, same keys, different transport of the two
  values.
* **Range vs legacy fixed cpd**: decided per process at startup from the collector's config
  (`cpd_min`/`cpd_max` present => range). Range mode: wire state beside the span, no `__bag.`
  attributes, TTL byte on the baggage, per-distance Bloom geometry. Legacy: `onStartFixed`,
  attributes, process-wide `BloomFilterM/K`. SB always uses the window layout and the wire entry,
  in both modes. Every campaign since September runs range mode.
* **`REVERSE_TRUSS`**: `on` wraps the processor (`wrapReverseCheckpointProcessor`) and makes the
  instrumentation ask for the trailer / header; `off` (vanilla in the campaigns) means no
  `CheckpointPreparer` and `PrepareCheckpoint` returns `("", false)`.
* **Head sampling** (`OTEL_SAMPLE_RATIO` < 1): the unsampled carrier form; processors never see
  non-recording spans.
* **`startAttributeBaggage`**: vanilla, SB and range-mode PB/CGPB report false and the
  interceptors skip the attribute read after span start; legacy fixed mode reports true.
* **Build tags**: `sb_nolehmer` selects plain end-event lists (`lehmer_off.go`).

## 5. Concurrency and lifetimes

**Per request**: everything in section 3 runs on the request's goroutine except the service's own
fan-out goroutines (DSB ComposePost starts one per downstream call) which run steps 1-3 and 11
concurrently for sibling calls. Shared per-request state is therefore: `childCount` (atomic),
`endEvents` + `childrenMutex` (every access under the mutex, including SB `OnStart`'s copy and the
server's final read), `RetMerge` (its own mutex), and the baggage map (written only before the
service runs; read concurrently afterwards). The start-ordinal race between concurrent siblings is
inherent: the ordinal is taken just before the span starts, so which sibling gets 1 depends on
scheduling (journal, Step 2c; it is why SB's `_o` distributions differ between builds).

**Process-wide state** (all created at package init or construction, never freed):

| state | file | protection | growth |
|---|---|---|---|
| `bridgeWires` (span ID -> wire entry) | `wire_state.go` | 64 mutex shards, XOR-folded span ID | one entry per live bridge span; store at `OnStart`, take at `OnEnd`; leaks only for spans that never end |
| `reverseCheckpointProcessor.states` | `reverse_state.go` | same design | spans without a wire entry (vanilla, legacy) |
| HP/LP buffers | each processor | `eventsLock` (`spanLock` in vanilla) | one flush interval of spans; swapped under the lock |
| `delayedEndEventsChan` | `sb_processor.go` | channel, 10,000 | bounded; drops counted (F-13) |
| `refusedIDs` | `refused_ids.go` | one mutex | two-generation dedup window, at most 2 x 65,536 IDs; records only with `RETCTX_REFUSED_RECORDS=on` |
| `sdkRetry` gauges | `sdk_retry.go` | atomics | bounded by refusal rate x delay |
| pools: `trailerMDs`, `trailerCatchers`, `baggageMaps` | `interceptors/server.go`, `client.go` | `sync.Pool` | per-call objects that gRPC copies before returning (checked against grpc-go's `SetTrailer` and `TrailerCallOption`) |
| `checkpointBlooms` (256 geometries) | `checkpoint_window.go` | immutable | |
| `BloomFilterM/K`, `rtBloomM/K` | `defs.go`, `reversetruss.go` | written at startup only | legacy geometry |
| counters `rtCkpt` ... and the signal handler | `reversetruss.go` | atomics; `sync.Once` | F-01 |
| `methodCache` per interceptor | `interceptors.go` | `sync.Map` | one entry per gRPC method |
| listeners: `:9464` census (`refused_ids.go`), `BRIDGES_PPROF` (`pprof.go`) | | started at init | F-10 |

**Package-level side effects at init** (run in every process that links the package, whatever
`BRIDGE_KIND`): `refused_ids.go` (env, optional file, listener), `pprof.go` (optional listener),
`wire_state.go` (registers the span-baggage source), `vanilla_processor.go` (`spanPadding`,
`grpcDeadline`, `grpcRetryEnabled` from env), `checkpoint_window.go` (`checkpointBlooms`),
`sdk_retry.go` (`sdkRetry` from env), `backend/reversetruss.go` (`rtBloom*` from env).
`backend/metric.go` and `log.go` are upstream.

**Goroutines**: per processor a ticker goroutine and a metrics goroutine; one goroutine per
exported chunk (`exportWG`); one per retried batch; the census flush goroutine when a records file
is set. The gRPC servers run calls on 32 reused stream workers (or GOMAXPROCS if larger;
`GRPC_STREAM_WORKERS`), falling back to a goroutine per call when all are busy.

**Lifetimes to keep in mind**: a wire entry and a reverse-state entry live exactly from `OnStart`
to `OnEnd`; the HTTP client span lives until the response body is closed (the generated client
always closes it); a `requestState` lives as long as the request context is referenced.

## 6. Review notes by area

Numbered as the review order of README section 11.

**1. `runtime/core/backend`.** `trace.go` is upstream plus the fast JSON paths; `GetSpanContext`
keeps upstream's error behaviour exactly (the fast parser refuses anything it does not recognise
so `encoding/json` decides). F-03 is upstream's. `carrier_json.go` is byte-for-byte checked
against `encoding/json` in its test, including the HTML-safe escapes and U+2028/9. `checkpoint.go`
is the whole SDK <-> instrumentation interface for the reverse path: one method,
`PrepareCheckpoint(span, returned) string`; everything else in the file is history (the key
family is kept only as a filter). `reversetruss.go`: the JSON envelope, `BuildRetCtx`, AMQ
segments, `RT_PARENTID` are legacy; the live parts are `EncodeCheckpointRetCtx*`,
`DecodeReturnedCheckpoints`, `RouteRetCtxWithDecision`, `MergeRetCtx`, `RetMerge`. Note that
`RouteRetCtxWithDecision` returns the input string unchanged when nothing changed (no
re-serialisation), which `mergePackedRetCtx` relies on being cheap. `reversetruss_packed.go`:
the raw envelope starts with `0x01`, which no base64 alphabet contains, so raw and text forms
cannot be confused; `validPackedRecords` walks the framing before any concatenation; `unsafe`
views are read-only by construction (strings).

**2. `otelcol` shared machinery.** `trace.go`: the processor is asked `startAttributeBaggage`
before the reverse wrapper goes around it (the wrapper adds attributes only at `PrepareCheckpoint`,
never at start). `checkpoint_distance.go`: `next` is the whole forward TTL protocol (decrement or
re-draw); `newTTL` draws in `[min-1, max-1]`, so a TTL of 255 fits a byte at `cpd_max = 256`;
`unwrap` treats a one-byte payload as no parent. `checkpoint_window.go`: `encodeWindowPayloads`
writes the export payload and the propagation into one buffer and sets the span's bits in place;
the test `checkpoint_window_encode_test.go` holds it to the filter-object path byte for byte.
`wire_state.go`: the baggage source registered at init is the only way a bridge span's `_br`
reaches the carrier in range mode. `pack.go`: four formats, two of them legacy, one of them unused
(section 7); the constants' comments now say which is which. `defs.go`: all legacy except
`ConfigResponse`.

**3. The processors.** The three bridges share about 700 lines of identical export, conversion
and config-discovery code (`flushBuffer`, `dispatchPriority`, `exportBatch`, `batchDropped`,
`batchSent`, `sendData`, `convert*`, `getConfigDiscoveryEndpoint`, `parseCheckpointDistance`,
`fetchFullConfig*`, `getConfigMap`, `Shutdown`, `ForceFlush`), with vanilla a fourth copy minus
the priorities. A reviewer can read them once in `sb_processor.go` and diff the others
(`diff <(sed -n '280,560p' pb_processor.go) <(sed -n '270,550p' cgpb_processor.go)` is nearly
empty). What is specific per processor is `OnStart`, `OnEnd` and the `convertAttributes` strip
list. Things checked: the HP-before-LP dispatch order; `spansFlushed` is counted before dispatch
so `sent + dropped` reconciles; `resourceOnce` captures the Resource once; `Shutdown` closes
`stopChan` once (a second `Shutdown` would panic on a closed channel; the SDK calls it once).
`vanilla_processor.go` is also where the export tunables live (`OTLP_DEADLINE_MS`, `OTLP_RETRY`,
`SPAN_PADDING_BYTES`). SB's `OnStart` is the heaviest function in the SDK path (1,472-byte frame,
decodes and re-encodes the inherited tail); `perf-own-code` restructures it.

**4. The reverse path.** `reverse_checkpoint.go`: `PrepareCheckpoint` is the one place that
routes; read it with `reverse_policy.go` open. The attribute read happens only when it has to
(no wire entry, SB's `force_lp`, or a server span's children markers); for a PB/CGPB client span
in range mode no attribute is read at all. `terminates(scheduled, root)` is the
`reverse_passthrough` switch. The root condition `depth == 0 || (RT_ROOT && server)` means a
service that is a root for one request and interior for another (DSB's `wrk2api` is always root)
is decided per span by depth, not per process. F-06 is about the vanilla branch.

**5. Operations.** `refused_ids.go`: counters are exact and cumulative; the per-trace dedup is a
window, so `traces_*` can double-count a trace whose spans are refused more than 5 s apart (the
file comment says so). `sdk_retry.go`: exactly one `done` per `schedule`; `suppressLP` is the only
cross-batch coupling. `pprof.go`: inert without the env var. `bloom`: `AddPrehashed`/`SetPrehashed`
take the raw 8-byte span ID; `splitHashes` with `h2 == 0` (probability 2^-32) sets the same bit k
times, which is harmless.

**6. The instrumentation.** The interceptors are the best-commented code in the fork; the
comments state the step numbers of the wrapper templates they replace and where every helper
lives. Things checked against grpc-go v1.72.1: `metadata.ValueFromIncomingContext` copies only
the key; `grpc.SetTrailer` copies the map (`metadata.Join`), so the pooled map is safe;
`TrailerCallOption.after` assigns the whole MD, so clearing `t.md` before `Put` is enough;
`AppendToOutgoingContext` appends rather than replaces, which is fine because every call starts
from the caller's context, never from a previous call's. The HTTP middleware's `withHeader` copies
the header map because a `RoundTripper` must not mutate its request. `header.go`'s alphabet is
64 distinct printable ASCII characters (base64.NewEncoding would panic otherwise) and the test
checks HPACK does not Huffman-code typical values. F-07, F-08, F-09 are the design questions here.

**7. Build time.** `ir_ot_interceptors.go` nodes generate no code: `declareInterceptor` emits one
constructor call with the collector client and the kind as a quoted literal (`ir.IRValue`).
`ir_ot_server.go` / `ir_ot_client.go`: the four live templates per side are the same code as the
interceptors in template form; the differences table in the journal (Step 2b) is exact: child
counter and `__seq`, the child attribute, SB's end events. The `U:` fast path parses hex without
checking errors (the user's `TODO: add assertions` comment): with an invalid hex ID the remote
context is zero, i.e. invalid, and the service runs with no parent, which is the same outcome as
the interceptors' malformed-carrier case. `wiring.go`: `OT_BRIDGE` is read when the node is
defined, i.e. while the spec runs, and baked into the generated code.

**8. The hooks.** `plugins/golang`: `TypedInstance` is the only change that touches every
generated process file (a non-service constructor argument gets a typed local instead of a
string); `ArgumentsForCall` makes variadic constructors bind per call. `plugins/grpc`: the
interceptor list is a wiring property, so order of calls = order of interceptors, and
`AddServerInterceptor` before or after `Deploy` both work; the generated server also turns on
stream workers (this is in the gRPC plugin, so wrapper builds get it too; `GRPC_STREAM_WORKERS=0`
restores gRPC's default). `plugins/http`: the generated handler now passes the request's values
to the service (`context.WithoutCancel(r.Context())`, no cancellation as before) and the client
sends the caller's values; both are needed for the middleware and change nothing else.

**9. Collectors.** `plugins/otelcol`: the collector container with a custom config
(`processCustomConfig` merges the dial address and the gRPC receiver endpoint into the user's
YAML without clobbering tuning); the collector client node is `NewOTCollectorTracer(ctx, addr,
port)`. `plugins/jaeger/ir_elasticsearch.go` adds the ES storage option.

**10. Specs.** `docker_nw.go` (SN no-work) is the spec every measurement uses: gRPC services
`InstrumentGRPC`, the two HTTP services `InstrumentHTTP`, retries 3, client pool 100 for HTTP.
`BLUEPRINT_BRIDGE_KIND` is set from the spec name for the deploy scripts. The trace-pressure
service creates `n` child spans with `__bag.force_lp` on a request's context; because they share
the parent context they all read the same `seqNum`, which is why SB has the `force_lp` escape.

## 7. Legacy paths and dead code

Nothing listed here was removed in this pass (functionality untouched); the list is for the
user's decision. "Unused" means no non-test caller in `runtime`, `plugins`, `examples/*/wiring`,
`examples/*/workflow` (generated build directories excluded).

| item | where | status |
|---|---|---|
| legacy fixed-cpd mode of PB/CGPB (`onStartFixed`, `__bag._br`, `__bag.prio`, `AttrBR`, `BloomFilterM/K`, `encodeBR` on the span path, `bridgeBytesKV` on attributes) | `pb_processor.go`, `cgpb_processor.go`, `pack.go`, `defs.go` | live only when the collector configures a single `cpd`; every campaign configures a range |
| JSON reverse envelope, AMQ segments, `BuildRetCtx`, `DecodeRetCtx` (used by the sample logger), `RT_PARENTID`, `rtBloom*`, `SetRTBloomParams` | `backend/reversetruss.go` | `BuildRetCtx` unused; the rest only matters for the JSON envelope nobody produces |
| `ReadReverseBaggage`, `ReverseTrussInputKey` | `backend/checkpoint.go` | tests only / filter only |
| `__rt_depth` (`reverseDepthBaggageKey`) | `reverse_checkpoint.go` | read, never written (F-06) |
| `spanHasChildren`, `isPathCheckpoint`, `StructuralBridgeProcessor.isCheckpoint` | `reverse_checkpoint.go` | unused (the `In` forms and `structuralCheckpoint` are used) |
| `getConfigMap` (6 copies), `getBaggageKeys` | processors, `defs.go` | unused |
| `packBR`, `unpackBR`, `packCGPBBR`, `unpackCGPBBR`, `traceIDHexTo16Bytes`, `varintEncode` (legacy only) | `pack.go` | unused outside tests / legacy |
| `AttrOC`, `AttrDepth`, `OCNameDelim` | `pack.go` | written by nothing; only stripped |
| `bloomFilter`, `ancestryMode` fields | PB, CGPB, SB structs | set, never read |
| `mu sync.RWMutex` | every processor | locked only by `Shutdown` / `ForceFlush`; serialises nothing else |
| `BAG_*`, `AncestryMode*`, `singleOTLPClient`, `serializeBloomFilter`, `deserializeBloomFilter`, `createEmptyBloomFilter` | `defs.go` | the priority / exact-bridge processors only |
| `eb`, `rc`, `priority`, `realtime` processors (3,559 lines) | `otelcol` | selectable with `BRIDGE_KIND`, not used by any script |
| `serverTemplate`, `clientSideTemplate` | `ir_ot_server.go`, `ir_ot_client.go` | never selected; would not compile if selected (imports) |
| `plugins/otel_with_interm`, `plugins/tracecoordinator`, `runtime/plugins/tracecoordinator`, `runtime/plugins/critpath` | | not imported anywhere |
| `bloom.Serialize/Deserialize/NewWithEstimates/Add/Test` | `bloom.go` | priority processor and tests |

## 8. Tests

Run from `runtime/`: `go test -race ./core/backend/ ./plugins/otelcol/ ./plugins/opentelemetry/interceptors/ ./plugins/bloom/`
(about 12 s). Benchmarks: `go test -run '^$' -bench . -benchmem <pkg>`.

| package / file | what it holds the code to |
|---|---|
| `backend/carrier_json_test.go` | fast JSON encoder and parser byte-identical to `encoding/json`, including binary baggage |
| `backend/checkpoint_test.go`, `reversetruss_test.go`, `retctx_text_test.go`, `retctx_cost_test.go` | returned checkpoints survive merge and fan-in; malformed locations rejected; TTL partitioning per hop; decision skips unknown segments; raw/text round trip; encode/merge costs |
| `otelcol/checkpoint_distance_test.go`, `checkpoint_window_test.go`, `checkpoint_window_encode_test.go` | forward TTL paths incl. concurrent fan-out; range discovery and bounds; window codec, geometry change at a checkpoint, reverse fan-in, concurrent transitions; the one-buffer encoder equals the filter path |
| `otelcol/reverse_checkpoint_test.go`, `received_checkpoint_test.go`, `reverse_ttl_test.go`, `reverse_policy_test.go`, `reverse_passthrough_test.go` | SDK decision before `End`; expired trusses coalesce, others forward; both span kinds spend hops; concurrent requests; original checkpoints never reject; rejected leaves draw fresh TTLs; `force_lp`; every policy's probabilities incl. depth_cubic; passthrough |
| `otelcol/structural_truss_test.go` | Lehmer round trips and chunking, end-group fallbacks, full SB payload round trip, fan-out trusses, fixed distance |
| `otelcol/refused_ids_test.go`, `sdk_retry_test.go`, `backpressure_test.go`, `export_cost_test.go`, `request_cost_test.go`, `microbench_test.go`, `reverse_sdk_cost_test.go`, `reverse_state_bench_test.go` | census on/off/bounded/file; retry modes; export costs and per-request benchmarks of every kind; arbitrary `__bag.` baggage still propagates on a bridge span |
| `interceptors/interceptors_test.go` (over gRPC and HTTP), `http_test.go`, `carrier_test.go`, `header_test.go`, `bench_test.go` | span tree, names, kinds; baggage; the attribute gate; unsampled; reverse context on success only; errors; child ordinals and attributes; SB end events; `requestState` keys; HTTP: no-write handlers, span ends at body close, transport errors; 5,000 random carriers vs the JSON path; malformed carriers; header alphabet and Huffman; per-call benchmark |
| `bloom/bloom_prehashed_test.go` | prehashed vs Murmur round trip and FPR |
| `plugins/opentelemetry/reverse_checkpoint_test.go` | compiles the wrapper templates; currently failing (F-11) |

Not covered by unit tests: the three processors' export loop against a real collector (covered
end to end by the harness and the campaigns), `pprof.go`, the spec files, `plugins/otelcol`.

## 9. What this pass changed

Comments and documentation only; `git diff` shows no changed code line other than three struct
fields that gained a trailing comment (checked with a non-comment diff; builds, vet, race tests
and gofmt unchanged). The user's uncommitted review comments were left exactly as they were.

* `runtime/plugins/otelcol/doc.go` (new): the package overview. The nine files that each
  repeated the same one-line package comment lost that line (Go wants one package comment).
* `reverse_checkpoint.go`: the doc comments of `reverseSpanState` and `reverseCheckpointProcessor`
  were one run-on block above the wrong type; split and placed; `isPathCheckpoint`, `isCheckpoint`
  and `spanHasChildren` now say they are unused.
* `sb_processor.go`: the `convertAttributes` doc comment was attached to `bridgeBytesKV`;
  moved and brought up to date (wire entry vs legacy attributes); stale notes removed (`AI_ADDED`,
  the commented-out `ANCESTRY_MODE` block, the duplicate `sbBufEntry` paragraph); `routeToPipeline`
  no longer says "single buffer".
* `pack.go`: every constant's comment now says whether it is range mode (wire entry), legacy fixed
  mode, or no longer written (`_oc`, `d`, `~`); the unused pack formats are marked.
* `defs.go`: which processors the legacy constants belong to.
* `pb_processor.go`, `cgpb_processor.go`: type comments say what each bridge is and that OnStart
  has a range and a legacy path; "retry-off client" corrected (it is `OTLP_RETRY`).
* `vanilla_processor.go`: `routeToPipeline` comment no longer promises a stage that does not exist.
* `backend/reversetruss.go`: a file header; `BuildRetCtx` marked unused. `backend/checkpoint.go`:
  the key family's comments say nothing writes them any more.
* `plugins/opentelemetry/ir_ot_server.go`, `ir_ot_client.go`: the 113- and 111-line
  commented-out copies of the original templates removed (git has them); the live but unselected
  `serverTemplate` / `clientSideTemplate` now say so.
* `plugins/opentelemetry/wiring.go`: the package doc mentions `InstrumentGRPC` / `InstrumentHTTP`.
* Docs: this file, `BUG_REPORT.md`, the header and sections 3.2 / 10 of `README.md`, a dated entry
  in `utils/grpc_interceptors/README.md`.

## 10. Suggested follow-ups

In rough order of value; none done here.

1. Fix the wrapper-template test fixture (F-11) so the templates have a test again.
2. Decide F-01 (signal handler), F-13 (DEE queue) and F-07 (reverse context on failed calls);
   the first is a two-line change, the others are protocol decisions.
3. Pull F-02's decoder fix from `perf-own-code` if that branch is not merged soon.
4. Delete the dead code in section 7 (one commit, no behaviour change, `-race` suite as the check),
   and the four unused processors if they are not coming back.
5. Factor the shared export / config-discovery code of the three bridges into one type they embed
   (about 700 lines fewer to review, and F-04/F-12 fixed once).
6. Regenerate `runtime/plugins/otelcol/README.md` (gomarkdoc) or delete it; it documents a
   two-argument `NewOTCollectorTracer` that no longer exists.
