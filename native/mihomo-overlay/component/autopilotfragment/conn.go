// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright 2026 Autopilot contributors.

package autopilotfragment

import (
	"context"
	"crypto/rand"
	"io"
	"math/big"
	"net"
	"os"
	"sync"
	"time"
)

// Conn preserves the byte stream while splitting selected logical Write calls.
// Only net.Conn is exposed: zero-copy/unwrap methods would let an upstream writer
// bypass this policy. Read, addresses and read deadlines delegate to the raw conn.
type Conn struct {
	net.Conn
	config *Config
	writeMu sync.Mutex
	deadlineMu sync.Mutex
	count uint64
	random func(int, int) (int, error)

	stateMu sync.Mutex
	closed bool
	closeErr error
	closeResult error
	closeOnce sync.Once
	done chan struct{}
	changed chan struct{}
	writeDeadline time.Time
	ctx context.Context
	watchStop chan struct{}
	detachOnce sync.Once
}

// NewConn binds cancellation to a handshake/stream-setup scope. Native integration
// must defer DetachContext when StreamConnContext returns: net.Dialer's context
// must not later close a successfully established, long-lived connection.
func NewConn(ctx context.Context, raw net.Conn, config *Config) (*Conn, error) {
	if raw == nil || !config.valid() { return nil, ErrInvalidConfig }
	if ctx == nil { ctx = context.Background() }
	conn := &Conn{Conn: raw, config: config, random: randomBetween, done: make(chan struct{}), changed: make(chan struct{}), ctx: ctx, watchStop: make(chan struct{})}
	if ctx.Done() != nil {
		go func() {
			select {
			case <-ctx.Done():
				conn.stateMu.Lock()
				active := conn.ctx != nil && !conn.closed
				if active { conn.markClosedLocked(ctx.Err()) }
				conn.stateMu.Unlock()
				if active { conn.closeRaw() }
			case <-conn.watchStop:
			case <-conn.done:
			}
		}()
	}
	return conn, nil
}

// DetachContext ends only setup-scope cancellation; deadlines and Close continue
// to govern writes and sleeps for the remaining lifetime of the connection.
func (c *Conn) DetachContext() {
	c.detachOnce.Do(func() {
		c.stateMu.Lock()
		c.ctx = nil
		close(c.watchStop)
		c.notifyLocked()
		c.stateMu.Unlock()
	})
}

func (c *Conn) notifyLocked() { close(c.changed); c.changed = make(chan struct{}) }
func (c *Conn) markClosedLocked(err error) {
	if c.closed { return }
	c.closed = true; c.closeErr = err; close(c.done); c.notifyLocked()
}
func (c *Conn) closeRaw() error { c.closeOnce.Do(func() { c.closeResult = c.Conn.Close() }); return c.closeResult }

func (c *Conn) Close() error {
	c.stateMu.Lock(); c.markClosedLocked(net.ErrClosed); c.stateMu.Unlock()
	return c.closeRaw()
}

func (c *Conn) SetWriteDeadline(deadline time.Time) error {
	c.deadlineMu.Lock(); defer c.deadlineMu.Unlock()
	if err := c.Conn.SetWriteDeadline(deadline); err != nil { return err }
	c.stateMu.Lock(); c.writeDeadline = deadline; c.notifyLocked(); c.stateMu.Unlock()
	return nil
}

func (c *Conn) SetDeadline(deadline time.Time) error {
	c.deadlineMu.Lock(); defer c.deadlineMu.Unlock()
	if err := c.Conn.SetDeadline(deadline); err != nil { return err }
	c.stateMu.Lock(); c.writeDeadline = deadline; c.notifyLocked(); c.stateMu.Unlock()
	return nil
}

func (c *Conn) state() (time.Time, <-chan struct{}, error) {
	c.stateMu.Lock(); defer c.stateMu.Unlock()
	if c.closed { return time.Time{}, c.changed, c.closeErr }
	if c.ctx != nil {
		if err := c.ctx.Err(); err != nil { return time.Time{}, c.changed, err }
	}
	deadline := c.writeDeadline
	if c.ctx != nil {
		if contextDeadline, ok := c.ctx.Deadline(); ok && (deadline.IsZero() || contextDeadline.Before(deadline)) { deadline = contextDeadline }
	}
	if !deadline.IsZero() && !time.Now().Before(deadline) { return deadline, c.changed, os.ErrDeadlineExceeded }
	return deadline, c.changed, nil
}

func (c *Conn) check() error { _, _, err := c.state(); return err }

func (c *Conn) pause(delayMillis int) error {
	until := time.Now().Add(time.Duration(delayMillis) * time.Millisecond)
	for {
		deadline, changed, err := c.state()
		if err != nil { return err }
		remaining := time.Until(until)
		if remaining <= 0 { return nil }
		if !deadline.IsZero() && time.Until(deadline) < remaining { remaining = time.Until(deadline) }
		if remaining <= 0 { continue }
		timer := time.NewTimer(remaining)
		select { case <-timer.C: case <-c.done: case <-changed: }
		if !timer.Stop() { select { case <-timer.C: default: } }
	}
}

// randomBetween follows Xray's half-open [low, high) convention; equal endpoints
// are fixed. Entropy errors fail the write instead of inventing a fallback split.
func randomBetween(low, high int) (int, error) {
	if high <= low + 1 { return low, nil }
	value, err := rand.Int(rand.Reader, big.NewInt(int64(high-low)))
	if err != nil { return 0, err }
	return low + int(value.Int64()), nil
}

func at(values []interval, index int) interval { if index >= len(values) { return values[len(values)-1] }; return values[index] }

func (c *Conn) writeAll(payload []byte) (int, error) {
	total := 0
	for total < len(payload) {
		if err := c.check(); err != nil { return total, err }
		count, err := c.Conn.Write(payload[total:])
		if count < 0 || count > len(payload)-total { return total, io.ErrShortWrite }
		total += count
		if err != nil { if stateErr := c.check(); stateErr != nil { return total, stateErr }; return total, err }
		if count == 0 { return total, io.ErrNoProgress }
	}
	return total, nil
}

func (c *Conn) Write(payload []byte) (int, error) {
	c.writeMu.Lock(); defer c.writeMu.Unlock()
	if err := c.check(); err != nil { return 0, err }
	// Saturation keeps an impossibly long-lived stream outside the packet window
	// rather than wrapping its counter and reapplying an initial-write policy.
	if c.count != ^uint64(0) { c.count++ }
	if len(payload) == 0 { count, err := c.Conn.Write(payload); if count != 0 { return 0, io.ErrShortWrite }; return count, err }
	if c.count < uint64(c.config.packets.low) || c.count > uint64(c.config.packets.high) { return c.writeAll(payload) }
	maxSplit, err := c.random(c.config.maxSplit.low, c.config.maxSplit.high)
	if err != nil { return 0, err }
	total := 0
	for segment := 0; total < len(payload); segment++ {
		length := at(c.config.lengths, segment)
		size, err := c.random(length.low, length.high)
		if err != nil { return total, err }
		if size > len(payload)-total || maxSplit > 0 && segment+1 >= maxSplit { size = len(payload)-total }
		written, err := c.writeAll(payload[total:total+size]); total += written
		if err != nil { return total, err }
		delay := at(c.config.delays, segment)
		if delay.high > 0 {
			millis, err := c.random(delay.low, delay.high)
			if err != nil { return total, err }
			// The final successful fragment has a delay too, as in normal Xray
			// packets mode. A zero delay never allocates a timer.
			if millis > 0 { if err := c.pause(millis); err != nil { return total, err } }
		}
		if err := c.check(); err != nil { return total, err }
	}
	return total, nil
}
