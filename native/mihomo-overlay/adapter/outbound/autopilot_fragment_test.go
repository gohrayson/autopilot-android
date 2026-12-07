// SPDX-License-Identifier: GPL-3.0-or-later
package outbound_test

import (
	"bytes"
	"context"
	"io"
	"net"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	C "github.com/metacubex/mihomo/constant"
)

type fragmentObservationConn struct { writes [][]byte }
func (c *fragmentObservationConn) Write(p []byte)(int,error){c.writes=append(c.writes,append([]byte(nil),p...));return len(p),nil}
func (c *fragmentObservationConn) Read([]byte)(int,error){return 0,io.EOF}
func (c *fragmentObservationConn) Close()error{return nil}
func (c *fragmentObservationConn) LocalAddr()net.Addr{return &net.TCPAddr{IP:net.IPv4(127,0,0,1),Port:1}}
func (c *fragmentObservationConn) RemoteAddr()net.Addr{return &net.TCPAddr{IP:net.IPv4(127,0,0,1),Port:2}}
func (c *fragmentObservationConn) SetDeadline(time.Time)error{return nil}
func (c *fragmentObservationConn) SetReadDeadline(time.Time)error{return nil}
func (c *fragmentObservationConn) SetWriteDeadline(time.Time)error{return nil}

func nativeFragmentOption()map[string]any{return map[string]any{"packets":[]int{1,3},"lengths":[][]int{{100,200}},"delays":[][]int{{0,0}},"max-split":[]int{0,0}}}
func nativeVlessMapping()map[string]any{return map[string]any{"name":"Autopilot native fragmentation fixture","type":"vless","server":"127.0.0.1","port":443,"uuid":"12345678-1234-4234-9234-123456789abc","network":"ws","tls":true,"servername":"fragment-fixture.example","client-fingerprint":"firefox","ws-opts":map[string]any{"path":"/fixture","headers":map[string]any{"Host":"fragment-fixture.example"}}}}

// This crosses the actual config decoder, VLESS constructor, WebSocket transport
// and native TLS implementation. No listener/provider is contacted: EOF is the
// deterministic peer response. Assertions observe raw Write boundaries, not TCP
// packet boundaries. The original TLS ClientHello bytes remain unchanged.
func TestAutopilotFragmentNativeParserActivatesBeforeWebsocketTLS(t *testing.T){
	for _,network:=range []string{"ws","tcp"}{t.Run(network,func(t *testing.T){
		mapping:=nativeVlessMapping();mapping["network"]=network
		policy:=nativeFragmentOption();policy["lengths"]=[][]int{{17,17}};mapping["tcp-fragment-opts"]=policy
		parsed,err:=adapter.ParseProxy(mapping);if err!=nil{t.Fatal("canonical native option was rejected",err)}
		wrapper,ok:=parsed.(*adapter.Proxy);if !ok{t.Fatal("unexpected parsed proxy wrapper")}
		vless,ok:=wrapper.ProxyAdapter.(*outbound.Vless);if !ok{t.Fatal("option did not produce VLESS")};defer vless.Close()
		raw:=&fragmentObservationConn{};ctx,cancel:=context.WithTimeout(context.Background(),time.Second);defer cancel()
		_,err=vless.StreamConnContext(ctx,raw,&C.Metadata{NetWork:C.TCP,Host:"target.example",DstPort:443})
		if err==nil{t.Fatal("EOF peer unexpectedly completed TLS")}
		if len(raw.writes)<2{t.Fatal("native tcp-fragment-opts was silently ignored")}
		for _,chunk:=range raw.writes{if len(chunk)>17{t.Fatal("ClientHello bypassed native fragmentation")}}
		stream:=bytes.Join(raw.writes,nil);if len(stream)<6||stream[0]!=22||stream[5]!=1{t.Fatal("fragmentation modified TLS ClientHello bytes")}
		if mapping["skip-cert-verify"]!=nil{t.Fatal("probe weakened TLS validation")}
	})}
}

func TestAutopilotFragmentNativeParserRejectsInvalidOrMisplacedSettings(t *testing.T){
	for _,mutate:=range []func(map[string]any){
		func(m map[string]any){m["tcp-fragment-opts"]=nil},
		func(m map[string]any){m["tcp-fragment-opts"]="ignored"},
		func(m map[string]any){m["tcp-fragment-opts"].(map[string]any)["packets"]=[]int{1,65}},
		func(m map[string]any){m["tcp-fragment-opts"].(map[string]any)["lengths"]=[][]int{{0,200}}},
		func(m map[string]any){m["tcp-fragment-opts"].(map[string]any)["unknown"]=true},
		func(m map[string]any){m["network"]="grpc"},
		func(m map[string]any){m["type"]="socks5"},
	}{mapping:=nativeVlessMapping();mapping["tcp-fragment-opts"]=nativeFragmentOption();mutate(mapping);if _,err:=adapter.ParseProxy(mapping);err==nil{t.Fatal("invalid native fragmentation was silently ignored")}}
	plain:=nativeVlessMapping();if _,err:=adapter.ParseProxy(plain);err!=nil{t.Fatal("ordinary VLESS compatibility changed",err)}
}
