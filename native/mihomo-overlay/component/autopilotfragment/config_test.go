// SPDX-License-Identifier: GPL-3.0-or-later
package autopilotfragment

import (
	"encoding/json"
	"errors"
	"math"
	"testing"
)

func fixtureOptions() map[string]any {
	return map[string]any{"packets": []int{1, 3}, "lengths": [][]int{{100, 200}}, "delays": [][]int{{0, 0}}, "max-split": []int{0, 0}}
}

func mustConfig(t *testing.T, options map[string]any) *Config {
	t.Helper(); value, err := Parse(options); if err != nil { t.Fatal(err) }; return value
}

func TestCanonicalJSONAndNativeNumberShapes(t *testing.T) {
	var value any
	if err := json.Unmarshal([]byte(`{"packets":[1,3],"lengths":[[100,200]],"delays":[[0,0]],"max-split":[0,0]}`), &value); err != nil { t.Fatal(err) }
	for _, raw := range []any{value, fixtureOptions()} {
		config, err := Parse(raw); if err != nil { t.Fatal(err) }
		if config.packets != (interval{1,3}) || config.lengths[0] != (interval{100,200}) || config.maxSplit != (interval{0,0}) { t.Fatal("canonical policy changed") }
		for _, network := range []string{"", "tcp", "ws"} { if err := config.ValidateNetwork(network); err != nil { t.Fatal(err) } }
		for _, network := range []string{"grpc", "h2", "xhttp", "udp", "TCP"} { if !errors.Is(config.ValidateNetwork(network), ErrUnsupportedNetwork) { t.Fatal("unsupported network accepted", network) } }
	}
}

func TestStrictKeysShapesBoundsAndNoTLSHelloMode(t *testing.T) {
	for _, raw := range []any{nil, true, "disabled", []any{}, map[string]any{}} { if _, err := Parse(raw); !errors.Is(err, ErrInvalidConfig) { t.Fatalf("accepted invalid object %T", raw) } }
	for _, edit := range []func(map[string]any){
		func(m map[string]any){m["extra"] = true}, func(m map[string]any){delete(m,"delays")},
		func(m map[string]any){m["packets"] = "tlshello"}, func(m map[string]any){m["packets"] = []int{0,1}},
		func(m map[string]any){m["packets"] = []int{3,1}}, func(m map[string]any){m["packets"] = []int{1,65}},
		func(m map[string]any){m["packets"] = []any{1,1.5}}, func(m map[string]any){m["packets"] = []any{1,"3"}},
		func(m map[string]any){m["packets"] = []any{true,3}}, func(m map[string]any){m["packets"] = []any{1,math.Inf(1)}},
		func(m map[string]any){m["lengths"] = nil}, func(m map[string]any){m["lengths"] = [][]int{}},
		func(m map[string]any){m["lengths"] = [][]int{{0,200}}}, func(m map[string]any){m["lengths"] = [][]int{{200,100}}},
		func(m map[string]any){m["lengths"] = [][]int{{1,65536}}}, func(m map[string]any){m["lengths"] = [][]int{{100}}},
		func(m map[string]any){m["lengths"] = make([][]int,65)}, func(m map[string]any){m["delays"] = [][]int{{-1,0}}},
		func(m map[string]any){m["delays"] = [][]int{{0,1001}}}, func(m map[string]any){m["delays"] = []int{0,0}},
		func(m map[string]any){m["max-split"] = []int{-1,0}}, func(m map[string]any){m["max-split"] = []int{0,4097}},
		func(m map[string]any){m["max-split"] = []int{2,1}}, func(m map[string]any){m["max-split"] = nil},
	} {
		options := fixtureOptions(); edit(options)
		if _, err := Parse(options); !errors.Is(err, ErrInvalidConfig) { t.Fatal("invalid configuration accepted") }
	}
}

func TestConfigurationCopiesCallerOwnedLists(t *testing.T) {
	options := fixtureOptions(); config := mustConfig(t, options)
	options["lengths"].([][]int)[0][0] = 0; options["packets"].([]int)[0] = 0; delete(options,"delays")
	if !config.valid() || config.lengths[0].low != 100 || config.packets.low != 1 { t.Fatal("configuration retained caller-owned memory") }
}

func TestHalfOpenRangeAndFixedEndpoints(t *testing.T) {
	seen := map[int]bool{}
	for n := 0; n < 2000; n++ {
		value, err := randomBetween(100,200); if err != nil { t.Fatal(err) }
		if value < 100 || value >= 200 { t.Fatal("range is not half-open", value) }; seen[value] = true
	}
	if len(seen) < 2 { t.Fatal("random range became fixed") }
	for _, pair := range []interval{{0,0},{100,100},{100,101}} { value, err := randomBetween(pair.low,pair.high); if err != nil || value != pair.low { t.Fatal("fixed/one-value range changed") } }
}
