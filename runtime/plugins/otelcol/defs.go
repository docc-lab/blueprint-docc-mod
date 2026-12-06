package otelcol

import (
	"github.com/blueprint-uservices/blueprint/runtime/plugins/bloom"
)

// Tomislav-RetCtx: baggage keys of the first (October 2025) priority processor
// (priority_processor.go), which carried the ancestry Bloom filter and hash array as separate
// `__bag.` attributes.  The bridges in use pack everything into one `_br` value (pack.go).
const (
	BAG_BLOOM_FILTER       = "__bag.bf"
	BAG_HASH_ARRAY         = "__bag.ha"
	BAG_ORDINAL_ARRAY      = "__bag.oa"
	BAG_END_EVENTS         = "__bag.ee"
	BAG_DELAYED_END_EVENTS = "__bag.dee"
)

// Ancestry tagging keys
const (
	AncestryModeKey  = "ancestry_mode"
	AncestryKey      = "ancestry"
	AncestryExtraKey = "ancestry2"
)

// AncestryMode selects the ancestry encoding of the priority processor (ANCESTRY_MODE at run
// time; one byte so the exported tag costs one byte).  The bridges in use set AncestryModePB
// and never read it.
type AncestryMode string

var (
	AncestryModePB     AncestryMode = AncestryMode(string([]byte{0x00})) // the ancestry Bloom filter
	AncestryModeHash   AncestryMode = AncestryMode(string([]byte{0x01})) // the hash array of ancestor IDs
	AncestryModeHybrid AncestryMode = AncestryMode(string([]byte{0x02})) // reserved; not implemented
)

// Manual toggle of the priority processor: when true, both high and low priority spans are
// exported via the high-priority OTLP client (single channel); when false, low priority spans
// use a separate OTLP client/endpoint.  The bridges in use always have one client and mark the
// priority with the "bridges-priority" header instead.
const singleOTLPClient = true

// Legacy fixed-cpd Bloom geometry (m = bit array size, k = number of hash functions),
// process-wide: PB/CGPB resize it at startup from the discovered cpd (fetchFullConfig).  Range
// mode does not use it: every window distance has its own geometry (checkpointBlooms,
// checkpoint_window.go).
var (
	BloomFilterM uint64 = 10 // Size of bit array in bits
	BloomFilterK uint   = 7  // Number of hash functions
)

// ConfigResponse represents the response from the config discovery endpoint
type ConfigResponse struct {
	Config map[string]interface{} `json:"config"`
}

// serializeBloomFilter converts a bloom filter to a base64-encoded string.
// Only serializes the bit array, not metadata (much more efficient than GobEncode).
func serializeBloomFilter(bf *bloom.BloomFilter) (string, error) {
	return bf.Serialize(), nil
}

// deserializeBloomFilter converts a base64-encoded string back to a bloom filter.
// Uses minimal deserialization (only the bit array).
func deserializeBloomFilter(serialized string) (*bloom.BloomFilter, error) {
	return bloom.Deserialize(serialized, BloomFilterM, BloomFilterK)
}

// createEmptyBloomFilter creates a new empty bloom filter
func createEmptyBloomFilter() *bloom.BloomFilter {
	return bloom.New(BloomFilterM, BloomFilterK)
}

// getBaggageKeys returns the keys from a baggage map for logging.  Unused.
func getBaggageKeys(baggage map[string]string) []string {
	keys := make([]string, 0, len(baggage))
	for k := range baggage {
		keys = append(keys, k)
	}
	return keys
}
