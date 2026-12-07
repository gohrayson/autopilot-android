// SPDX-License-Identifier: GPL-3.0-or-later
package autopilotfragment

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"testing"
	"time"
)

type recordedConn struct {
	mu sync.Mutex
	writes [][]byte
	limit int
	failAt int
	failure error
	zero bool
	closed bool
	writeAt chan struct{}
	readDeadline, writeDeadline time.Time
}
func (c *recordedConn) Write(p []byte) (int,error) {
	c.mu.Lock(); defer c.mu.Unlock()
	if c.closed { return 0,net.ErrClosed }
	if c.zero { return 0,nil }
	n:=len(p); if c.limit>0 && n>c.limit { n=c.limit }
	c.writes=append(c.writes,append([]byte(nil),p[:n]...))
	if c.writeAt!=nil { select { case c.writeAt<-struct{}{}: default: } }
	if c.failAt>0 && len(c.writes)==c.failAt { return n,c.failure }
	return n,nil
}
func (c *recordedConn) Read(p []byte)(int,error){return 0,io.EOF}
func (c *recordedConn) Close()error{c.mu.Lock();c.closed=true;c.mu.Unlock();return nil}
func (c *recordedConn) LocalAddr()net.Addr{return &net.TCPAddr{IP:net.IPv4(127,0,0,1),Port:1}}
func (c *recordedConn) RemoteAddr()net.Addr{return &net.TCPAddr{IP:net.IPv4(127,0,0,1),Port:2}}
func (c *recordedConn) SetDeadline(t time.Time)error{c.mu.Lock();c.readDeadline=t;c.writeDeadline=t;c.mu.Unlock();return nil}
func (c *recordedConn) SetReadDeadline(t time.Time)error{c.mu.Lock();c.readDeadline=t;c.mu.Unlock();return nil}
func (c *recordedConn) SetWriteDeadline(t time.Time)error{c.mu.Lock();c.writeDeadline=t;c.mu.Unlock();return nil}
func (c *recordedConn) snapshot()[][]byte{c.mu.Lock();defer c.mu.Unlock();out:=make([][]byte,len(c.writes));for i,b:=range c.writes{out[i]=append([]byte(nil),b...)};return out}
func sizes(writes [][]byte)[]int{out:=make([]int,len(writes));for i,b:=range writes{out[i]=len(b)};return out}
func sameSizes(got [][]byte,want ...int)bool{if len(got)!=len(want){return false};for i,b:=range got{if len(b)!=want[i]{return false}};return true}
func newFixtureConn(t *testing.T, options map[string]any, raw net.Conn) *Conn {t.Helper();conn,err:=NewConn(context.Background(),raw,mustConfig(t,options));if err!=nil{t.Fatal(err)};t.Cleanup(func(){conn.Close()});return conn}

func TestMeasuredPolicyFragmentsOnlyFirstThreeLogicalWritesAndPreservesBytes(t *testing.T){
	raw:=&recordedConn{};conn:=newFixtureConn(t,fixtureOptions(),raw)
	var expected []byte
	for i:=0;i<4;i++{p:=bytes.Repeat([]byte{byte(i+1)},1000);expected=append(expected,p...);before:=len(raw.snapshot());n,err:=conn.Write(p);if err!=nil||n!=len(p){t.Fatal(n,err)};calls:=raw.snapshot()[before:];if i<3{if len(calls)<2{t.Fatal("fragmentation inactive")};for index,b:=range calls{if index<len(calls)-1&&(len(b)<100||len(b)>=200){t.Fatal("fragment size not half-open",sizes(calls))}}}else if !sameSizes(calls,1000){t.Fatal("packet window leaked",sizes(calls))}}
	if !bytes.Equal(bytes.Join(raw.snapshot(),nil),expected){t.Fatal("byte stream changed")}
}

func TestSegmentIndexRestartsAndClampsAtLastRangeAndMaxSplit(t *testing.T){
	options:=fixtureOptions();options["lengths"]=[][]int{{2,2},{3,3}}
	raw:=&recordedConn{};conn:=newFixtureConn(t,options,raw)
	for i:=0;i<2;i++{before:=len(raw.snapshot());if n,err:=conn.Write([]byte("abcdefghij"));err!=nil||n!=10{t.Fatal(n,err)};if !sameSizes(raw.snapshot()[before:],2,3,3,2){t.Fatal("segment ranges did not restart/clamp",sizes(raw.snapshot()[before:]))}}
	options["max-split"]=[]int{2,2};limited:=&recordedConn{};limitedConn:=newFixtureConn(t,options,limited);limitedConn.Write([]byte("abcdefghij"));if !sameSizes(limited.snapshot(),2,8){t.Fatal("max split did not send final remainder",sizes(limited.snapshot()))}
}

func TestPacketWindowIsInclusiveAndEmptyWriteCountsAsAWrite(t *testing.T){
	options:=fixtureOptions();options["packets"]=[]int{2,3};options["lengths"]=[][]int{{2,2}}
	raw:=&recordedConn{};conn:=newFixtureConn(t,options,raw)
	for i:=1;i<=4;i++{before:=len(raw.snapshot());conn.Write([]byte("abcde"));want:=[]int{5};if i==2||i==3{want=[]int{2,2,1}};if !sameSizes(raw.snapshot()[before:],want...){t.Fatal("packet window not inclusive",i)}}
	emptyRaw:=&recordedConn{};emptyConn:=newFixtureConn(t,options,emptyRaw);emptyConn.Write(nil);before:=len(emptyRaw.snapshot());emptyConn.Write([]byte("abcde"));if !sameSizes(emptyRaw.snapshot()[before:],2,2,1){t.Fatal("empty write did not count")}
}

func TestDelayRangesRestartClampAndIncludeFinalFragmentWithoutSleepingWhenSampledZero(t *testing.T){
	options:=fixtureOptions();options["lengths"]=[][]int{{2,2}};options["delays"]=[][]int{{0,1},{0,2}}
	conn:=newFixtureConn(t,options,&recordedConn{});var delayHigh []int
	conn.random=func(low,high int)(int,error){if low==0&&high>0{delayHigh=append(delayHigh,high)};return low,nil}
	conn.Write([]byte("abcde"));conn.Write([]byte("fghij"));want:=[]int{1,2,2,1,2,2}
	if len(delayHigh)!=len(want){t.Fatal("final fragment delay omitted",delayHigh)};for index,value:=range want{if delayHigh[index]!=value{t.Fatal("delay ranges did not restart/clamp",delayHigh)}}
}

func TestPartialWriteErrorAndZeroProgressNeverLoseOrDuplicateBytes(t *testing.T){
	options:=fixtureOptions();options["lengths"]=[][]int{{5,5}};payload:=[]byte("abcdefghijklmnop")
	raw:=&recordedConn{limit:2};conn:=newFixtureConn(t,options,raw);if n,err:=conn.Write(payload);err!=nil||n!=len(payload){t.Fatal(n,err)};if !bytes.Equal(bytes.Join(raw.snapshot(),nil),payload){t.Fatal("partial writes changed bytes")}
	sentinel:=errors.New("fixture write failure");failed:=&recordedConn{limit:2,failAt:2,failure:sentinel};failedConn:=newFixtureConn(t,options,failed);n,err:=failedConn.Write(payload);if n!=4||!errors.Is(err,sentinel){t.Fatal("wrong partial error count",n,err)};if !bytes.Equal(bytes.Join(failed.snapshot(),nil),payload[:n]){t.Fatal("partial failure changed consumed prefix")}
	stalled:=&recordedConn{zero:true};stalledConn:=newFixtureConn(t,options,stalled);if n,err:=stalledConn.Write(payload);n!=0||!errors.Is(err,io.ErrNoProgress){t.Fatal("zero-progress write did not fail",n,err)}
}

func TestNoEntropyOrPauseCallsForZeroDelayAndRandomErrorsPropagate(t *testing.T){
	raw:=&recordedConn{};conn:=newFixtureConn(t,fixtureOptions(),raw);calls:=0
	conn.random=func(low,high int)(int,error){calls++;if low==0&&high==0&&calls>1{t.Fatal("zero delay sampled")};return low,nil}
	conn.Write(make([]byte,250));if calls!=4{t.Fatal("unexpected max-split/length sampling count",calls)}
	sentinel:=errors.New("fixture entropy failure");failed:=newFixtureConn(t,fixtureOptions(),&recordedConn{});failed.random=func(int,int)(int,error){return 0,sentinel};if n,err:=failed.Write([]byte("payload"));n!=0||!errors.Is(err,sentinel){t.Fatal(n,err)}
}

func delayedOptions()map[string]any{options:=fixtureOptions();options["lengths"]=[][]int{{1,1}};options["delays"]=[][]int{{1000,1000}};return options}
func awaitWrite(t *testing.T,ch <-chan struct{}){t.Helper();select{case <-ch:case <-time.After(2*time.Second):t.Fatal("write did not start")}}
type result struct{n int;err error}
func awaitResult(t *testing.T,ch <-chan result)result{t.Helper();select{case value:=<-ch:return value;case <-time.After(2*time.Second):t.Fatal("blocked write did not stop");return result{}}}

func TestCloseAndContextCancelInterruptDelayIncludingFinalFragment(t *testing.T){
	for _,mode:=range []string{"close","cancel"}{t.Run(mode,func(t *testing.T){raw:=&recordedConn{writeAt:make(chan struct{},1)};ctx,cancel:=context.WithCancel(context.Background());defer cancel();conn,err:=NewConn(ctx,raw,mustConfig(t,delayedOptions()));if err!=nil{t.Fatal(err)};defer conn.Close();done:=make(chan result,1);go func(){n,err:=conn.Write([]byte("x"));done<-result{n,err}}();awaitWrite(t,raw.writeAt);if mode=="cancel"{cancel()}else{conn.Close()};value:=awaitResult(t,done);if value.n!=1||value.err==nil{t.Fatal("final fragment delay was not interruptible",value)};if mode=="cancel"&&!errors.Is(value.err,context.Canceled){t.Fatal(value.err)}})}
}

func TestChangedAndExpiredWriteDeadlinesInterruptDelayAndCanBeCleared(t *testing.T){
	raw:=&recordedConn{writeAt:make(chan struct{},1)};conn:=newFixtureConn(t,delayedOptions(),raw);done:=make(chan result,1);go func(){n,err:=conn.Write([]byte("xy"));done<-result{n,err}}();awaitWrite(t,raw.writeAt)
	if err:=conn.SetWriteDeadline(time.Now().Add(-time.Second));err!=nil{t.Fatal(err)};value:=awaitResult(t,done);if value.n!=1||!errors.Is(value.err,os.ErrDeadlineExceeded){t.Fatal("deadline update did not wake delay",value)}
	if err:=conn.SetWriteDeadline(time.Time{});err!=nil{t.Fatal(err)};conn.DetachContext();if err:=conn.check();err!=nil{t.Fatal("cleared deadline retained failure",err)}
}

func TestContextDetachmentPreservesEstablishedStream(t *testing.T){
	raw:=&recordedConn{};ctx,cancel:=context.WithCancel(context.Background());conn,err:=NewConn(ctx,raw,mustConfig(t,fixtureOptions()));if err!=nil{t.Fatal(err)};defer conn.Close();conn.DetachContext();conn.DetachContext();cancel()
	if n,err:=conn.Write([]byte("established stream"));err!=nil||n!=18{t.Fatal("expired setup context killed established stream",n,err)}
}

func TestConcurrentWritesRemainWholeAndConnMethodsDelegate(t *testing.T){
	options:=fixtureOptions();options["packets"]=[]int{1,64};options["lengths"]=[][]int{{1,1}};raw:=&recordedConn{};conn:=newFixtureConn(t,options,raw)
	var workers sync.WaitGroup;for _,letter:=range []byte{'a','b','c','d'}{workers.Add(1);go func(b byte){defer workers.Done();if n,err:=conn.Write(bytes.Repeat([]byte{b},20));err!=nil||n!=20{t.Errorf("concurrent write failed: %d %v",n,err)}}(letter)};workers.Wait();all:=bytes.Join(raw.snapshot(),nil);if len(all)!=80{t.Fatal("wrong stream length")};seen:=map[byte]bool{};for offset:=0;offset<len(all);offset+=20{block:=all[offset:offset+20];if !bytes.Equal(block,bytes.Repeat(block[:1],20))||seen[block[0]]{t.Fatal("logical writes interleaved")};seen[block[0]]=true}
	if conn.LocalAddr().String()!=raw.LocalAddr().String()||conn.RemoteAddr().String()!=raw.RemoteAddr().String(){t.Fatal("addresses changed")};if _,err:=conn.Read(make([]byte,1));!errors.Is(err,io.EOF){t.Fatal("read not delegated")}
	deadline:=time.Now().Add(time.Hour);conn.SetDeadline(deadline);raw.mu.Lock();if raw.writeDeadline!=deadline||raw.readDeadline!=deadline{t.Error("deadline not delegated")};raw.mu.Unlock();conn.SetReadDeadline(time.Time{})
}

func TestRealTCPPeerReceivesExactlyTheOriginalByteStream(t *testing.T){
	listener,err:=net.Listen("tcp","127.0.0.1:0");if err!=nil{t.Fatal(err)};defer listener.Close();payload:=bytes.Repeat([]byte("byte-preserving-native-fragment-"),100);received:=make(chan []byte,1);failures:=make(chan error,1)
	go func(){peer,err:=listener.Accept();if err!=nil{failures<-err;return};defer peer.Close();peer.SetReadDeadline(time.Now().Add(2*time.Second));data,err:=io.ReadAll(peer);if err!=nil{failures<-err;return};received<-data}()
	raw,err:=net.DialTimeout("tcp",listener.Addr().String(),time.Second);if err!=nil{t.Fatal(err)};conn:=newFixtureConn(t,fixtureOptions(),raw);if n,err:=conn.Write(payload);err!=nil||n!=len(payload){t.Fatal(n,err)};conn.Close()
	select{case data:=<-received:if !bytes.Equal(data,payload){t.Fatal("TCP peer observed changed bytes")};case err:=<-failures:t.Fatal(err);case <-time.After(3*time.Second):t.Fatal("TCP peer timed out")}
}
