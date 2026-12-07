// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 Autopilot contributors.

// Package autopilotfragment implements Autopilot's bounded TCP write fragmentation.
// It deliberately does not implement TLS-record rewriting or tlshello mode.
package autopilotfragment

import (
	"encoding/json"
	"errors"
	"math"
	"reflect"
	"strconv"
)

const (
	Version = "v1.19.32-autopilot-fragment.1"
	MaxPacket = 64
	MaxLength = 65535
	MaxDelayMillis = 1000
	MaxSplit = 4096
	MaxRanges = 64
)

var (
	ErrInvalidConfig = errors.New("autopilot tcp-fragment-opts: invalid configuration")
	ErrUnsupportedNetwork = errors.New("autopilot tcp-fragment-opts: only tcp and ws networks are supported")
)

type interval struct { low, high int }

// Config is immutable after Parse. No caller-owned slices or maps are retained.
type Config struct {
	packets interval
	lengths []interval
	delays []interval
	maxSplit interval
}

// Parse accepts only the canonical four-key native object. The native adapter
// calls this before Mihomo's weak decoder, so strings, booleans, nulls, fractional
// numbers and unknown keys cannot silently turn a policy into a disabled default.
func Parse(raw any) (*Config, error) {
	object, ok := raw.(map[string]any)
	if !ok || len(object) != 4 { return nil, ErrInvalidConfig }
	for key := range object {
		switch key { case "packets", "lengths", "delays", "max-split": default: return nil, ErrInvalidConfig }
	}
	packets, err := pair(object["packets"], 1, MaxPacket)
	if err != nil { return nil, err }
	lengths, err := intervals(object["lengths"], 1, MaxLength)
	if err != nil { return nil, err }
	delays, err := intervals(object["delays"], 0, MaxDelayMillis)
	if err != nil { return nil, err }
	maxSplit, err := pair(object["max-split"], 0, MaxSplit)
	if err != nil { return nil, err }
	return &Config{packets: packets, lengths: lengths, delays: delays, maxSplit: maxSplit}, nil
}

func (c *Config) ValidateNetwork(network string) error {
	switch network { case "", "tcp", "ws": return nil; default: return ErrUnsupportedNetwork }
}

func (c *Config) valid() bool {
	if c == nil || !bounded(c.packets, 1, MaxPacket) || !bounded(c.maxSplit, 0, MaxSplit) || len(c.lengths) == 0 || len(c.lengths) > MaxRanges || len(c.delays) == 0 || len(c.delays) > MaxRanges { return false }
	for _, value := range c.lengths { if !bounded(value, 1, MaxLength) { return false } }
	for _, value := range c.delays { if !bounded(value, 0, MaxDelayMillis) { return false } }
	return true
}

func bounded(value interval, min, max int) bool { return value.low >= min && value.high >= value.low && value.high <= max }

func sequence(raw any) (reflect.Value, bool) {
	if raw == nil { return reflect.Value{}, false }
	value := reflect.ValueOf(raw)
	if value.Kind() != reflect.Slice && value.Kind() != reflect.Array { return reflect.Value{}, false }
	return value, true
}

func pair(raw any, min, max int) (interval, error) {
	values, ok := sequence(raw)
	if !ok || values.Len() != 2 { return interval{}, ErrInvalidConfig }
	low, okLow := integer(values.Index(0).Interface(), min, max)
	high, okHigh := integer(values.Index(1).Interface(), min, max)
	if !okLow || !okHigh || high < low { return interval{}, ErrInvalidConfig }
	return interval{low, high}, nil
}

func intervals(raw any, min, max int) ([]interval, error) {
	values, ok := sequence(raw)
	if !ok || values.Len() < 1 || values.Len() > MaxRanges { return nil, ErrInvalidConfig }
	result := make([]interval, values.Len())
	for index := range result {
		value, err := pair(values.Index(index).Interface(), min, max)
		if err != nil { return nil, err }
		result[index] = value
	}
	return result, nil
}

func integer(raw any, min, max int) (int, bool) {
	if raw == nil { return 0, false }
	if number, ok := raw.(json.Number); ok {
		value, err := strconv.ParseFloat(string(number), 64)
		if err != nil || math.IsNaN(value) || math.IsInf(value, 0) || math.Trunc(value) != value || value < float64(min) || value > float64(max) { return 0, false }
		return int(value), true
	}
	value := reflect.ValueOf(raw)
	switch value.Kind() {
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		n := value.Int(); if n < int64(min) || n > int64(max) { return 0, false }; return int(n), true
	case reflect.Uint, reflect.Uint8, reflect.Uint16, reflect.Uint32, reflect.Uint64:
		n := value.Uint(); if n < uint64(min) || n > uint64(max) { return 0, false }; return int(n), true
	case reflect.Float32, reflect.Float64:
		n := value.Float(); if math.IsNaN(n) || math.IsInf(n, 0) || math.Trunc(n) != n || n < float64(min) || n > float64(max) { return 0, false }; return int(n), true
	default:
		return 0, false
	}
}
