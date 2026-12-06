# Tracing code: prospective bug report

Tomislav-RetCtx: findings of the 2026-10-19 review pass over the tracing code on branch
`code-review` (HEAD `7abfa16e` plus the uncommitted review comments). Nothing here has been
changed in the code; every item is a report for the user to decide on. Line numbers refer to the
working tree on 2026-10-19. Companion documents: `README.md` (the map) and `REVIEW.md` (the
review notes) in this directory.

Severity: **medium** = can lose data or crash a service in a situation the deployments can
reach; **low** = wrong in principle, unreachable or harmless in the current setup; **test** =
only the test suite is affected; **design** = a choice to make, not a defect.

| id | severity | where | one line |
|---|---|---|---|
| F-01 | medium | `runtime/core/backend/reversetruss.go:438` | the BRIDGES_RT counter dump exits the process on SIGTERM/SIGINT, skipping Blueprint's graceful shutdown and the final span flush |
| F-02 | medium (fixed on `perf-own-code`, merged into `retctx-grpc-interceptors`) | `runtime/plugins/otelcol/structural_truss.go:200` | a corrupt `_br` can make SB allocate a slice of any size (panic) at span start |
| F-03 | low | `runtime/core/backend/trace.go:64` | the JSON carrier parser panics on an empty `TraceFlags` string |
| F-04 | low | `pb_processor.go:983`, `cgpb_processor.go:986`, `sb_processor.go:1192` (also eb, rc, priority) | config discovery says 60 attempts but gives up after 30; response bodies are deferred inside the loop |
| F-05 | low | `sb_processor.go:1158` vs `pb_processor.go:943` | `checkpointDistance` is set differently by SB and PB/CGPB under the same range config |
| F-06 | low | `runtime/plugins/otelcol/reverse_checkpoint.go:112` | the vanilla reverse path reads a `__rt_depth` baggage key nothing writes; vanilla spans are always depth 0 |
| F-07 | design | `runtime/plugins/opentelemetry/interceptors/server.go:252` | on a failed call the reverse context is computed (trusses consumed) and then dropped |
| F-08 | low | `runtime/plugins/opentelemetry/interceptors/client.go:378` | a bridge client interceptor panics when a call is made outside a traced server request |
| F-09 | low | `plugins/opentelemetry/wiring.go:141`, `plugins/grpc/wiring.go:154` | `InstrumentGRPC`/`InstrumentHTTP` on a service deployed with the other transport is silently a no-op |
| F-10 | low | `runtime/plugins/otelcol/refused_ids.go:231` | every process opens :9464 at package init; local runs race for the port |
| F-11 | test | `plugins/opentelemetry/testdata/reverse_checkpoint_test.go.txt:52` | the generated-wrapper test fixture implements the old `PrepareCheckpoint` signature, so all 36 subtests fail |
| F-12 | low | `runtime/plugins/otelcol/vanilla_processor.go:262`, same in the bridges | a tick flush running during Shutdown can dispatch exports after `exportWG.Wait` returned |
| F-13 | design | `runtime/plugins/otelcol/sb_processor.go:712` | the delayed end-event queue drops entries when full (the user's open review question) |
| F-14 | low | `runtime/plugins/otelcol/checkpoint_window.go:82` | a PB process that receives a CGPB payload silently re-roots |
| F-15 | medium | `vanilla_processor.go:621`, `pb_processor.go:775`, `cgpb_processor.go:779`, `sb_processor.go:995` (and eb, rc, priority, realtime) | the exported span status code is the SDK's code copied without mapping, so Error is exported as OK and Ok as ERROR |

---

## F-01 (medium): counter dump exits the process on a signal

`runtime/core/backend/reversetruss.go:438-463`, `installCounterDump`. The first call to any of
`CountCheckpoint`, `CountTrussReceived`, `CountLeafReject`, `CountLocalCheckpoint` installs a
handler for SIGINT and SIGTERM that logs the counters and calls `os.Exit(0)`.

Blueprint's generated process already handles `os.Interrupt` (`runtime/plugins/golang/namespace.go:243`)
by calling `Namespace.Shutdown`, which stops the gRPC servers and the span processors (their
`Shutdown` runs a final `flushBuffer` and waits for in-flight exports). Both handlers receive the
signal; the reversetruss one exits immediately, so:

* the last `SBExportInterval` (100 ms) of spans and every export still in flight are lost;
* the final `*_processor_metrics` snapshot that `Shutdown` logs never appears;
* the process exits with status 0 whatever the signal was.

Scenario: `kubectl delete pod` or a rolling restart of any bridge service with `REVERSE_TRUSS=on`
that has produced at least one checkpoint. Steady-state measurements are unaffected (the campaign
reads counters while the pods run), but any accounting that relies on the shutdown snapshot or on
the last batch is short by up to one flush interval per pod.

Suggested fix: dump the counters without exiting (let the signal reach Blueprint's handler), or
dump them from the processors' `Shutdown` instead of from a signal handler.

## F-02 (medium, fixed on `perf-own-code`): unbounded allocation from a corrupt `_br`

`runtime/plugins/otelcol/structural_truss.go:200-210`, `unpackEndGroup`, plain-list branch:
`ends = make([]int, 0, count)` where `count` comes straight from the wire (`header >> 1`).
`unpackStructuralTail` bounds the number of ordinals by the remaining bytes (`n > len(buf)`),
but the end-group count has no such bound, so a header such as `0x80 0x80 0x80 0x80 0x10`
(count 2^30, plain list) asks for an 8 GB slice: `runtime: makeslice: cap out of range` or an
out-of-memory kill. The Lehmer branch is safe (its count is bounded by the bitmap width, which is
checked against the buffer).

Reached from `StructuralBridgeProcessor.OnStart` (`unpackStructuralBR`) for every incoming
request that carries `_br` baggage, i.e. one malformed carrier (a bug in a peer, memory
corruption, or a hostile client of an internal service) crashes the whole service process and
fails every request in flight.

The previous session found and fixed this on branch `perf-own-code` (commit `c869767c`, "SB span
start: two small steps, inherited tail as bytes, no Lehmer allocations"), which was merged into
`retctx-grpc-interceptors` on 2026-10-19; `code-review` still has the old decoder.

## F-03 (low): JSON carrier parser panics on an empty `TraceFlags`

`runtime/core/backend/trace.go:64-68`, `GetSpanContext` (upstream code): `hex.DecodeString("")`
returns an empty slice and no error, and `flag_bytes[0]` then panics. The fast parser
(`carrier_json.go`, `parseCarrierFast`) passes the `TraceFlags` string through unchecked, so a
carrier `{"baggage":{},"trace_ctx":{"TraceID":"...","SpanID":"...","TraceFlags":"",...}}` panics
the generated server wrapper. Every carrier the wrappers produce has two hex digits
(`appendSpanContextJSON`), so only a hand-made or corrupted carrier reaches this. The
interceptors' compact carrier (`interceptors/carrier.go`) has a fixed one-byte flags field and is
not affected.

Suggested fix: `if len(flag_bytes) != 1 { return ..., error }`.

## F-04 (low): config discovery retries are 30, not 60; bodies deferred in a loop

`fetchFullConfigFromEndpointWithRetries` in `pb_processor.go:979-1045`, `cgpb_processor.go:982-1048`,
`sb_processor.go:1187-1256` (and the unused eb, rc and priority processors): the loop runs
`attempt <= 60` and the comment says "Max 60 attempts (60 seconds)", but every retry branch is
`if attempt < 30 { sleep; continue }` followed by a return, so the 30th failure returns. The
effective startup budget is 30 s, and the "after 60 attempts" error at the end of the function is
unreachable. Also `defer resp.Body.Close()` inside the loop keeps up to 30 non-200 response bodies
open until the function returns.

Startup only; with the collector normally up within seconds this never triggers. Suggested fix: one
constant for the bound, and close the body in the loop iteration.

## F-05 (low): `checkpointDistance` differs by kind under a range config

`sb_processor.go:1158-1160` sets `cpd = int64(rangeConfig.max)` when a range is configured;
`pb_processor.go:943-945` and `cgpb_processor.go:946-948` set `cpd = 0`. In range mode nothing
reads `checkpointDistance` (`wrapReverseCheckpointProcessor` uses it only when the range is off,
and the OnStart paths branch on `checkpointRange.enabled()` first), so the difference is harmless
today, but the `Successfully discovered full config` log line reports a different
`checkpoint_distance` per kind, and any future reader of the field would get inconsistent values.
SB also does not resize `BloomFilterM`/`BloomFilterK` and `backend.SetRTBloomParams` in fixed mode
as PB/CGPB do (SB's own filters use `checkpointBlooms`, so only legacy AMQ segments would notice).

## F-06 (low): the vanilla reverse path reads a baggage key nothing writes

`reverse_checkpoint.go:112` reads `__rt_depth` (`reverseDepthBaggageKey`) from the parent's
baggage to learn a vanilla span's absolute depth. No code in the repository writes that key
(grep over `runtime` and `plugins`: the only references are this read and the derived attribute
name). So with `BRIDGE_KIND=v` and `REVERSE_TRUSS=on` every vanilla span has depth 0, counts as a
root, and `reversePolicy.terminates` absorbs every returned truss at the first hop; the
probabilistic policies never see a non-root vanilla span, and the `checkpoint.v` segment kind is
produced only by leaf rejection at depth 0.

The campaigns run vanilla with `REVERSE_TRUSS=off` (`run_local.sh:103`, the derive scripts), so
this is unexercised. Decision for the user: drop vanilla from `wrapReverseCheckpointProcessor`
(and `SegVanillaCheckpoint`), or have the instrumentation propagate the depth.

## F-07 (design): a failed call consumes its children's trusses and then drops the result

`interceptors/server.go:252-265`, `serverRetCtx`, and the same order in the server wrapper
templates: `PrepareCheckpoint` runs after the service returned, whatever the error. It consumes
the trusses the children returned (routing them, possibly turning this span into a reverse
checkpoint and counting it), and only afterwards the reverse context is discarded because a
failed call sends none (gRPC drops the response, so the wrappers' `retCtx` field; the interceptor
mirrors that on purpose, journal "Known differences"). The segments the policy decided to
*forward* are therefore lost on every failed call, with nothing counted.

Both implementations agree, so this is not a regression; it is a question of what the protocol
should do on errors. The trailer (gRPC) and the response header (HTTP) can carry the reverse
context on a failed call if that is wanted.

## F-08 (low): bridge client interceptor panics outside a traced request

`interceptors/client.go:377-386`, `prepare`: `ctx.Value("childCount").(*atomic.Uint64)` is an
unchecked type assertion, as in the wrapper templates ("Server always sets these values, so we can
skip ok checks"). A gRPC call made from a context that did not pass through a traced server (a
process's startup code, a background goroutine, the `gotests` container calling a service
directly, a future HTTP handler without middleware) panics in every bridge build. With interceptors
this is easier to hit than with wrappers, because the interceptor is installed on every client of
the service regardless of who calls it. Vanilla builds are unaffected (`countChildren` is false).

Suggested fix: when the counter is missing, send no ordinal (no `__seq`, no end event) instead of
panicking; the callee then starts a new window, which is what happens for a root today.

## F-09 (low): instrumentation of the wrong transport is a silent no-op

`InstrumentGRPC` records the interceptor nodes as the `grpc.interceptors` property of
`<service>.grpc_server` / `.grpc_client` (`plugins/grpc/wiring.go:154-168`); `InstrumentHTTP` does
the same with `http.middleware` on `<service>.http_server` / `.http_client`. If the service is
then deployed with the other transport, or not deployed over the network at all, the property is
never read, the interceptors are never instantiated and the service is simply untraced, with no
error at build time. `Instrument` (wrappers) cannot fail this way: its nodes are in the pointer
chain and get built whatever the transport.

Suggested fix: have `Deploy` fail (or at least warn) when a `grpc.interceptors` property is set on
a node that is not being built, or verify at the end of the wiring spec that every instrumented
service's pointer ends in the matching server node.

## F-10 (low): a listener on :9464 in every process at package init

`refused_ids.go:231-247`: unless `RETCTX_REFUSED_PORT=0`, every process that links `otelcol`
starts an HTTP server on `:9464` at init, census on or off. One process per pod on Kubernetes, so
no conflict there; under `utils/grpc_interceptors/run_local.sh` all 14 services share one network
namespace, so 13 of them log "retctx refused-trace census endpoint not started" and whichever won
the port serves the census of one process only. Harmless locally (the census is not used there)
but noisy, and it means the default differs between the two environments. The file-flush
goroutine's `time.Tick` is a deliberate process-lifetime ticker.

## F-11 (test): the generated-wrapper test fixture is stale

`plugins/opentelemetry/reverse_checkpoint_test.go` renders the four real wrapper templates into a
temporary module and runs `testdata/reverse_checkpoint_test.go.txt` against them. That fixture's
fake tracer provider implements `PrepareCheckpoint(span trace.Span)` (line 52), the contract from
before the reverse context was returned by value. `backend.CheckpointPreparer` now requires
`PrepareCheckpoint(span trace.Span, returned string) string` (`runtime/core/backend/checkpoint.go:204`),
so `backend.PrepareCheckpoint` finds no preparer, never calls the fake, and all 36 subtests fail
(`calls=0`, "caller did not hand the received trusses", "invalid reverse-context envelope"). The
fixture also still expects the reverse context to be read back from the `__bag.rev` attribute and
passed in through `__bag.rev_in`.

The wrapper templates themselves are validated end to end (every bridge kind: 2000/2000 traces
identical to the interceptor builds, `utils/grpc_interceptors/README.md`). The failure predates the
interceptor work (journal, Step 2d: it fails the same way at `d0f40602`). Fix: port the fixture's
provider to the current signature and to the raw-in-process / text-on-the-wire conventions
(`backend.RetCtxText`, `RetCtxFromText`), then this test becomes useful again as the only test of
the wrapper templates.

## F-12 (low): a tick flush racing Shutdown

Every processor's `processEvents` launches `go p.flushBuffer()` on each tick
(`vanilla_processor.go:262`, `pb_processor.go:294`, `cgpb_processor.go:284`, `sb_processor.go:372`).
`Shutdown` closes `stopChan`, waits for the ticker goroutine (which runs one final synchronous
flush), then `exportWG.Wait()`, then stops the OTLP client. A tick flush that started just before
the stop can still be between its buffer swap and its `exportWG.Add(1)` when `Wait` returns with a
zero counter; its exports then run against a stopped client and are counted as dropped (they are
the last batch of spans). `sync.WaitGroup` also documents that an `Add` with a zero counter must
happen before `Wait`. Shutdown only, and a window of microseconds, so rare; the fix is a second
WaitGroup (or a mutex) that `Shutdown` waits on for flushes in progress.

## F-13 (design): the delayed end-event queue drops when full

`sb_processor.go:712-719` (the user's review comment is here): `delayedEndEventsChan` holds 10,000
entries; when it is full the DEE triple is dropped and `dee_dropped` counted. Facts for the
decision:

* Only interior server spans produce entries (a leaf has no end events), and every interior
  service makes outgoing calls, each of whose client spans drains the whole queue at start
  (`delayedQueue` loop). So the queue only grows while server spans end faster than client spans
  start in that process: a burst, or a service whose outgoing calls happen before its children
  end (not the case for the DSB services, whose server spans end after their children).
* A dropped entry loses the end order of the *last* children of one parent for one trace; the
  trace itself and its checkpoints are intact (the drop is in the orthogonal truss, not in the
  path).
* An unbounded queue bounds memory by burst length times about 40 bytes per entry; the drain is
  per client span start, so a long backlog would make one span start slow.
* An alternative that needs no queue: export the summary on the server span itself (it is the
  span that produced it) and let reconstruction attach it, instead of riding on the next outgoing
  span of the process. That changes the wire format (paper Figure 6).

## F-14 (low): a PB process re-roots on a CGPB payload

`checkpoint_window.go:82`: `hasParent = ok && int(parentTTL) < distance && (callGraph || len(parentHA) == 0)`.
A path-bridge process that receives a window payload with a trailing hash array (from a caller
built as CGPB) treats itself as a root: depth restarts at 0 and the window is cut. All services of
a deployment are built with the same `OT_BRIDGE`, so this is only a guard against a mixed
deployment, which the project does not run; noting it because nothing logs the re-root.

## F-15 (medium): the exported status code is swapped between Ok and Error

Every processor's `convertStatus` does `tracepb.Status_StatusCode(status.Code)`, copying the
SDK's `codes.Code` value into the OTLP enum. The two are numbered differently: in the SDK
`Unset = 0, Error = 1, Ok = 2` (`go.opentelemetry.io/otel/codes`), in OTLP
`STATUS_CODE_UNSET = 0, STATUS_CODE_OK = 1, STATUS_CODE_ERROR = 2`. So a span whose status was set
to Error (`span.SetStatus(codes.Error, ...)`) is exported as OK, and one set to Ok as ERROR. The
official exporter transform maps the values explicitly (`otlptrace/internal/tracetransform`).

What is affected: only spans on which something called `SetStatus`. The instrumentation records
errors with `span.RecordError` (an exception event) and never sets the status, so the DSB traces
carry `UNSET` everywhere and the campaigns are not affected; a trace consumer that keys on the
status code (Jaeger's error flag, a collector processor) would be misled for any service that
does set it. Found on 2026-10-19 while writing the direct OTLP encoder, which keeps the unmapped
value on purpose so that the exported bytes stay identical (`otlp_wire.go`, file comment); the
fix belongs in one place there (`encodeSpan`, the Status field) once the old behaviour no longer
has to be matched.
