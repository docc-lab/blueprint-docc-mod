// Package otelcol is Blueprint's collector client for OpenTelemetry and the home of the
// RetCtx bridges: the span processors that decide which spans are checkpoints, pack the
// bridge state that travels with each request, and export spans to the collector in two
// priority classes.
//
// Tomislav-RetCtx: how the package fits together (docs/tracing/README.md maps the whole fork,
// docs/tracing/REVIEW.md holds the review notes).
//
// Entry point.  NewOTCollectorTracer (trace.go) builds one OpenTelemetry tracer provider per
// service process with exactly one span processor, chosen by the BRIDGE_KIND environment
// variable, and wraps that processor in the reverse-checkpoint processor
// (reverse_checkpoint.go) when REVERSE_TRUSS=on.
//
// Processors.  Every processor implements the SDK's SpanProcessor and does its own OTLP
// export:
//
//	vanilla_processor.go   v      plain export, one buffer; also defines the export tunables
//	                              the others share (grpcDeadline, grpcRetryEnabled, spanPadding)
//	pb_processor.go        pb     path bridge: a checkpoint window of Bloom-filtered ancestors
//	cgpb_processor.go      cgpb   call-graph + path bridge: PB plus fan-out witnesses (HA)
//	sb_processor.go        sb     structural bridge: the CGPB core plus start ordinals and
//	                              end-event trusses (structural_truss.go)
//	eb_processor.go, random_processor.go, realtime_processor.go, priority_processor.go
//	                              earlier or control processors: selectable, not used by the
//	                              current experiments
//
// Bridge state.  In range mode (the collector configures cpd_min/cpd_max) a bridge span's
// state never touches the OTel attribute store: checkpoint_window.go (PB/CGPB) and
// sb_processor.go compute it at OnStart and keep it beside the span in wire_state.go
// (bridgeWires), from where the instrumentation reads the outgoing `_br` baggage
// (backend.AppendSpanBaggage) and OnEnd takes the export payload.  The legacy fixed-cpd mode
// of PB/CGPB (onStartFixed) still writes `__bag.` attributes.  pack.go holds the byte
// layouts, checkpoint_distance.go the CPD range and the forward TTL byte.
//
// Reverse path.  reverse_checkpoint.go implements backend.CheckpointPreparer: before a span
// ends, the instrumentation hands it the reverse context the span's children returned and
// gets back what to forward upstream (reverse_policy.go decides; reverse_state.go holds the
// per-span state of spans that have no wire entry).
//
// Export.  Each bridge keeps a high-priority (checkpoints) and a low-priority buffer, flushes
// them every SBExportInterval in SBBatchSize chunks, and tags every OTLP call with the
// "bridges-priority" gRPC metadata the collector's priority processor reads.  Refused batches
// are counted by refused_ids.go and optionally retried once by sdk_retry.go.
//
// Diagnostics.  pprof.go (BRIDGES_PPROF) and the *_processor_metrics log lines.
package otelcol
