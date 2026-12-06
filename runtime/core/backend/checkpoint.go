package backend

import (
	"strings"

	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/trace"
)

// ReverseBaggageKey was the SDK-to-instrumentation carrier of the reverse context: the SDK
// wrote its decision to this attribute and the wrapper read it back to put it on the RPC
// response.  Tomislav-RetCtx: PrepareCheckpoint now returns the carrier directly, so nothing
// writes this attribute any more; the key family is kept so IsReverseBaggageKey still keeps it
// out of forward baggage and exports (and ReadReverseBaggage still serves the tests).
const ReverseBaggageKey = "__bag.rev"

// Tomislav-RetCtx: ReverseTrussInputKey was how received trusses reached the SDK on a live
// span; they are now the `returned` argument of PrepareCheckpoint.  Kept for the same reason.
const ReverseTrussInputKey = "__bag.rev_in"

// IsReverseBaggageKey identifies private return carriers and SDK decision state.
// None of these attributes should enter forward baggage or span exports.
func IsReverseBaggageKey(key attribute.Key) bool {
	return key == ReverseBaggageKey || strings.HasPrefix(string(key), ReverseBaggageKey+"_")
}

// CheckpointPreparer is implemented by Blueprint's tracing SDK. Its synchronous
// hook finalizes checkpointing while the span is still mutable: OTel OnEnd gets
// a read-only snapshot, which is too late to write reverse baggage.
type CheckpointPreparer interface {
	// Returns the carrier to forward upstream. Tomislav-RetCtx: returning it means
	// the caller does not have to read it back off the span. Reading a recording
	// span's attributes locks it and runs a full dedupe pass with a fresh map, so a
	// read-back costs far more than passing the value.
	PrepareCheckpoint(span trace.Span, returned string) string
}

// Tomislav-RetCtx: PrepareCheckpoint asks the SDK to finish its checkpoint decision. Call once,
// after attaching received trusses and final span attributes, before reading
// reverse baggage and ending the span. False means no SDK decision was possible;
// instrumentation must forward the received trusses unchanged in that case.
func PrepareCheckpoint(provider trace.TracerProvider, span trace.Span, returned string) (string, bool) {
	if !span.IsRecording() {
		return "", false
	}
	if preparer, ok := provider.(CheckpointPreparer); ok {
		return preparer.PrepareCheckpoint(span, returned), true
	}
	return "", false
}

// ReadReverseBaggage extracts the SDK's encoded return carrier from a recording
// span. Instrumentation carries it upstream or adds it to the fan-in accumulator.
func ReadReverseBaggage(span trace.Span) string {
	if readable, ok := span.(interface{ Attributes() []attribute.KeyValue }); ok {
		for _, attr := range readable.Attributes() {
			if attr.Key == ReverseBaggageKey {
				return attr.Value.AsString()
			}
		}
	}
	return ""
}
