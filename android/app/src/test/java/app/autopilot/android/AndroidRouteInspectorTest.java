package app.autopilot.android;

import org.json.*;
import org.junit.Test;
import javax.net.ssl.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

public final class AndroidRouteInspectorTest {
    private static final String HOST="route-fixture.example";
    private static class Backend implements AndroidRouteInspector.Backend {
        volatile JSONObject settings;volatile AndroidRouteInspector.Context context;volatile JSONObject response;
        final AtomicInteger reads=new AtomicInteger();final List<String> logs=new CopyOnWriteArrayList<>();
        Backend(int port)throws Exception{settings=new JSONObject().put("directDomains",new JSONArray().put(HOST)).put("proxyDomains",new JSONArray());context=new AndroidRouteInspector.Context(this,1,1,port,"Fixture VPN","installed rules",AndroidRouteInspector.savedRules(settings));}
        public AndroidRouteInspector.Context context(){return context;}public JSONObject settings(){return settings;}
        public JSONObject connections(long timeout)throws Exception{reads.incrementAndGet();return response;}
        public void diagnostic(String phase,String code,long time){logs.add(phase+":"+code+":"+time);}
    }
    private static JSONObject record(int source,AndroidRouteInspector.Context context,JSONArray chains)throws Exception{return new JSONObject().put("id","fixture-owned-connection").put("rule","DomainSuffix").put("rulePayload",HOST).put("chains",chains).put("metadata",new JSONObject().put("host",HOST).put("sourcePort",Integer.toString(source)).put("sourceIP","127.0.0.1").put("inboundName",AndroidRouteInspector.INBOUND).put("inboundPort",Integer.toString(context.port)).put("network","tcp"));}
    private static JSONObject response(JSONObject... records)throws Exception{JSONArray rows=new JSONArray();for(JSONObject record:records)rows.put(record);return new JSONObject().put("id","fixture-action").put("method","getConnections").put("code",0).put("data",new JSONObject().put("connections",rows).toString());}
    private static String failure(AndroidRouteInspector.Check check)throws Exception{try{check.result.get(3,TimeUnit.SECONDS);fail("A route verdict must not be fabricated");return "";}catch(ExecutionException failure){assertTrue(String.valueOf(failure.getCause()),failure.getCause() instanceof AndroidRouteInspector.Failure);return ((AndroidRouteInspector.Failure)failure.getCause()).code;}}
    private static void routeFailure(String expected,JSONObject response,Backend backend)throws Exception{try{AndroidRouteInspector.route(response,HOST,42001,backend.context);fail("Malformed or unmatched native connection must not produce a verdict");}catch(AndroidRouteInspector.Failure failure){assertEquals(expected,failure.code);}}
    @Test public void pinnedDoubleEncodedResponseAcceptsOnlyExactOwnedDirectOrSelectedVpn()throws Exception{
        Backend backend=new Backend(39001);JSONObject direct=record(42001,backend.context,new JSONArray().put("DIRECT"));
        assertEquals("DIRECT",AndroidRouteInspector.route(response(new JSONObject().put("unrelated","malformed"),direct),HOST,42001,backend.context));
        assertEquals("VPN",AndroidRouteInspector.route(response(record(42001,backend.context,new JSONArray().put("Fixture VPN").put("AUTOPILOT"))),HOST,42001,backend.context));
        JSONObject wrongPort=record(42001,backend.context,new JSONArray().put("DIRECT"));wrongPort.getJSONObject("metadata").put("sourcePort",42001);
        routeFailure("CONNECTION_NOT_FOUND",response(wrongPort),backend);
        JSONObject badEnvelope=response(direct);badEnvelope.put("data",new JSONObject(badEnvelope.getString("data")));routeFailure("CORE_RESPONSE_INVALID",badEnvelope,backend);
        badEnvelope=response(direct).put("method","getTraffic");routeFailure("CORE_RESPONSE_INVALID",badEnvelope,backend);
        badEnvelope=response(direct).put("code",-1);routeFailure("CORE_RESPONSE_INVALID",badEnvelope,backend);
        badEnvelope=response(direct).put("code",0.5);routeFailure("CORE_RESPONSE_INVALID",badEnvelope,backend);
    }
    @Test public void inboundHostPortNetworkAndLoopbackMustAllMatchAndAmbiguityIsRejected()throws Exception{
        Backend backend=new Backend(39001);
        for(String key:List.of("host","sourcePort","sourceIP","inboundName","inboundPort","network")){
            JSONObject row=record(42001,backend.context,new JSONArray().put("DIRECT"));row.getJSONObject("metadata").put(key,"different");routeFailure("CONNECTION_NOT_FOUND",response(row),backend);
        }
        JSONObject direct=record(42001,backend.context,new JSONArray().put("DIRECT"));routeFailure("CONNECTION_AMBIGUOUS",response(direct,direct),backend);
        direct.getJSONObject("metadata").put("inboundPort",39001);routeFailure("CONNECTION_NOT_FOUND",response(direct),backend);
    }
    @Test public void matchedRecordRequiresRealRouteMetadataAndKnownCompleteChain()throws Exception{
        Backend backend=new Backend(39001);
        for(String field:List.of("id","rule","rulePayload")){JSONObject row=record(42001,backend.context,new JSONArray().put("DIRECT"));row.put(field,42);routeFailure("CORE_RESPONSE_INVALID",response(row),backend);}
        for(JSONArray chain:List.of(new JSONArray(),new JSONArray().put("AUTOPILOT"),new JSONArray().put("unknown").put("AUTOPILOT"),new JSONArray().put("DIRECT").put("AUTOPILOT"),new JSONArray().put("Fixture VPN").put("AUTOPILOT").put("unknown"),new JSONArray().put(4)))routeFailure("ROUTE_UNKNOWN",response(record(42001,backend.context,chain)),backend);
    }
    @Test public void diagnosticListenerIsUnpinnedLoopbackTcpAndPreservesRules()throws Exception{
        Map<String,Integer> ports=new HashMap<>();JSONObject config=VpnEngine.configuration(List.of(),ports);String rules=config.getJSONArray("rules").toString();
        VpnEngine.addRouteInspectorListener(config,39001);JSONObject listener=config.getJSONArray("listeners").getJSONObject(0);
        assertEquals(AndroidRouteInspector.INBOUND,listener.getString("name"));assertEquals("mixed",listener.getString("type"));assertEquals("127.0.0.1",listener.getString("listen"));assertFalse(listener.getBoolean("udp"));assertFalse(listener.has("proxy"));assertFalse(listener.has("rule"));assertEquals(rules,config.getJSONArray("rules").toString());assertTrue(ports.isEmpty());
        try{VpnEngine.addRouteInspectorListener(config,39001);fail("Duplicate diagnostic listener");}catch(IOException expected){}
        for(int port:new int[]{53,1023,27000,28000,28999,65536})assertFalse(AndroidRouteInspector.validPort(port));
    }
    @Test public void boundedConnectParserRejectsRefusalTruncationAndOversizedHeaders()throws Exception{
        AndroidRouteInspector.readConnect(new ByteArrayInputStream("HTTP/1.1 200 Connection established\r\n\r\n".getBytes(StandardCharsets.US_ASCII)));
        for(String input:List.of("HTTP/1.1 502 Bad Gateway\r\n\r\n","HTTP/1.1 200 OK\r\n","HTTP/1.1 200 OK\r\nX: "+"a".repeat(9000)+"\r\n\r\n"))try{AndroidRouteInspector.readConnect(new ByteArrayInputStream(input.getBytes(StandardCharsets.US_ASCII)));fail("Unverifiable proxy response");}catch(AndroidRouteInspector.Failure expected){}
    }
    @Test public void cancellationAndDeadlineCloseOnlyOwnedSocketAndCoalesceRepeatedChecks()throws Exception{
        for(boolean deadline:new boolean[]{false,true})try(ProxyFixture proxy=new ProxyFixture(false);Socket unrelated=new Socket("127.0.0.1",proxy.port())){
            // This socket is independent of the inspector and remains open throughout cancellation.
            Backend backend=new Backend(proxy.port());
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->()->{},deadline?250:3000)){
                AndroidRouteInspector.Check check=inspector.inspect(HOST);assertTrue(proxy.request.await(2,TimeUnit.SECONDS));
                assertEquals("CHECK_BUSY",failure(inspector.inspect(HOST)));if(!deadline)check.cancel();
                assertEquals(deadline?"CHECK_TIMEOUT":"CHECK_CANCELLED",failure(check));assertTrue(proxy.closedByClient.await(2,TimeUnit.SECONDS));assertFalse(unrelated.isClosed());assertEquals(0,backend.reads.get());
                assertTrue(backend.logs.stream().noneMatch(value->value.contains(HOST)||value.contains("127.0.0.1")));
            }
        }
    }
    @Test public void settingsSelectionProfileAndEngineRacesCannotPublishLateVerdict()throws Exception{
        for(String mutation:List.of("settings","selection","profile","engine","cancel"))try(ProxyFixture proxy=new ProxyFixture(true)){
            Backend backend=new Backend(proxy.port());CountDownLatch handshake=new CountDownLatch(1),release=new CountDownLatch(1);
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{handshake.countDown();assertTrue(release.await(2,TimeUnit.SECONDS));return ()->{};},3000)){
                AndroidRouteInspector.Check check=inspector.inspect(HOST);assertTrue(handshake.await(2,TimeUnit.SECONDS));backend.response=response(record(proxy.sourcePort.get(),backend.context,new JSONArray().put("DIRECT")));
                AndroidRouteInspector.Context old=backend.context;
                if(mutation.equals("settings"))backend.settings=new JSONObject(backend.settings.toString()).put("directDomains",new JSONArray()).put("proxyDomains",new JSONArray().put(HOST));
                if(mutation.equals("selection"))backend.context=new AndroidRouteInspector.Context(old.owner,1,2,old.port,"New VPN",old.rules,old.savedRules);
                if(mutation.equals("profile"))backend.context=new AndroidRouteInspector.Context(old.owner,2,1,old.port,old.selected,old.rules,old.savedRules);
                if(mutation.equals("engine"))backend.context=null;
                if(mutation.equals("cancel"))inspector.invalidate();release.countDown();
                assertEquals("ROUTING_CHANGED",failure(check));assertEquals(0,backend.reads.get());
            }finally{release.countDown();}
        }
    }
    @Test public void freshConnectionPublishesObservedMismatchAndSafeReportOmitsPrivateDetails()throws Exception{
        try(ProxyFixture proxy=new ProxyFixture(true)){
            Backend backend=new Backend(proxy.port());
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{backend.response=response(record(socket.getLocalPort(),backend.context,new JSONArray().put("Fixture VPN").put("AUTOPILOT")));return ()->{};},3000)){
                AndroidRouteInspector.Result result=inspector.inspect(HOST).result.get(2,TimeUnit.SECONDS);
                assertEquals("DIRECT",result.expected);assertEquals("VPN",result.actual);assertFalse(result.matches);assertTrue(result.checkedAt>0);assertFalse(result.safeReport().contains(HOST));assertFalse(result.safeReport().contains("Fixture VPN"));assertEquals(1,backend.reads.get());
            }
        }
    }
    @Test(timeout=10000) public void preferenceMonitorCanInvalidateWhileFinalObservationWaitsForSettings()throws Exception{
        Object preferences=new Object();CountDownLatch nativeRead=new CountDownLatch(1),continueRead=new CountDownLatch(1),settingsRead=new CountDownLatch(1);AtomicBoolean armed=new AtomicBoolean();
        try(ProxyFixture proxy=new ProxyFixture(true)){
            Backend backend=new Backend(proxy.port()){
                @Override public JSONObject settings(){if(armed.get())settingsRead.countDown();synchronized(preferences){return super.settings();}}
                @Override public JSONObject connections(long timeout)throws Exception{JSONObject value=super.connections(timeout);nativeRead.countDown();assertTrue(continueRead.await(2,TimeUnit.SECONDS));armed.set(true);return value;}
            };
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{backend.response=response(record(socket.getLocalPort(),backend.context,new JSONArray().put("DIRECT")));return ()->{};},4000)){
                AndroidRouteInspector.Check check=inspector.inspect(HOST);assertTrue(nativeRead.await(2,TimeUnit.SECONDS));
                Thread setter=new Thread(()->{synchronized(preferences){continueRead.countDown();try{assertTrue(settingsRead.await(2,TimeUnit.SECONDS));}catch(InterruptedException failure){throw new AssertionError(failure);}backend.context=null;inspector.invalidate();}},"route-fixture-preference-writer");setter.setDaemon(true);setter.start();
                assertEquals("ROUTING_CHANGED",failure(check));setter.join(2000);assertFalse("Preference writer and inspector must not invert their monitors",setter.isAlive());
            }finally{continueRead.countDown();}
        }
    }
    @Test public void realPlatformTlsRejectsSelfSignedFixtureBeforeReadingAnyRoute()throws Exception{
        KeyStore keys=KeyStore.getInstance("PKCS12");try(InputStream input=getClass().getResourceAsStream("/route-inspector-untrusted.p12")){assertNotNull("Committed credential-free test certificate",input);keys.load(input,"fixture-only".toCharArray());}
        KeyManagerFactory managers=KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());managers.init(keys,"fixture-only".toCharArray());SSLContext server=SSLContext.getInstance("TLS");server.init(managers.getKeyManagers(),null,null);
        try(ProxyFixture proxy=new ProxyFixture(true,server)){
            Backend backend=new Backend(proxy.port());try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend)){
                assertEquals("TLS_UNTRUSTED",failure(inspector.inspect(HOST)));assertEquals(0,backend.reads.get());
            }
        }
    }
    @Test public void onlySavedNormalizedRulesAreEligibleAndStoppedInspectorCannotStart()throws Exception{
        Backend backend=new Backend(39001);AndroidRouteInspector inspector=new AndroidRouteInspector(backend);
        try{for(String domain:List.of("https://"+HOST,HOST.toUpperCase(Locale.ROOT),"other.example"))assertEquals("SAVED_RULE_REQUIRED",failure(inspector.inspect(domain)));backend.context=null;assertEquals("LISTENER_UNAVAILABLE",failure(inspector.inspect(HOST)));inspector.close();assertEquals("CHECK_STOPPED",failure(inspector.inspect(HOST)));}finally{inspector.close();}
    }
    @Test public void nativeRejectionInvalidatesBeforeMutationAndCannotPublishLateObservedRoute()throws Exception{
        try(ProxyFixture proxy=new ProxyFixture(true)){
            Backend backend=new Backend(proxy.port());CountDownLatch tls=new CountDownLatch(1),release=new CountDownLatch(1);AtomicBoolean nativeReject=new AtomicBoolean();
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{tls.countDown();assertTrue(release.await(2,TimeUnit.SECONDS));return ()->{};},3000)){
                AndroidRouteInspector.Check check=inspector.inspect(HOST);assertTrue(tls.await(2,TimeUnit.SECONDS));
                AndroidRouteInspector.Context old=backend.context;
                backend.context=null;inspector.invalidate();assertEquals("ROUTING_CHANGED",failure(check));
                nativeReject.set(true);backend.context=new AndroidRouteInspector.Context(old.owner,old.profile,old.selection+1,old.port,"REJECT",old.rules,old.savedRules);release.countDown();
                assertTrue(nativeReject.get());assertEquals(0,backend.reads.get());assertTrue(check.result.isCompletedExceptionally());
            }finally{release.countDown();}
        }
    }
    @Test(timeout=10000) public void completionConsumerCanReadAndMutateSettingsWithoutInspectorMonitorDeadlock()throws Exception{
        Object preferences=new Object();
        try(ProxyFixture proxy=new ProxyFixture(true)){
            CountDownLatch finalSettingsRead=new CountDownLatch(1),writerHolding=new CountDownLatch(1);AtomicBoolean afterNativeRead=new AtomicBoolean();
            Backend backend=new Backend(proxy.port()){
                @Override public JSONObject settings(){JSONObject value;synchronized(preferences){value=super.settings();}if(afterNativeRead.getAndSet(false)){finalSettingsRead.countDown();try{assertTrue(writerHolding.await(2,TimeUnit.SECONDS));}catch(InterruptedException failure){throw new AssertionError(failure);}}return value;}
                @Override public JSONObject connections(long timeout)throws Exception{JSONObject value=super.connections(timeout);afterNativeRead.set(true);return value;}
            };
            CountDownLatch handshake=new CountDownLatch(1),release=new CountDownLatch(1),callbackStarted=new CountDownLatch(1),callback=new CountDownLatch(1);AtomicReference<Throwable> writerFailure=new AtomicReference<>();
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{backend.response=response(record(socket.getLocalPort(),backend.context,new JSONArray().put("DIRECT")));handshake.countDown();assertTrue(release.await(2,TimeUnit.SECONDS));return ()->{};},3000)){
                AndroidRouteInspector.Check check=inspector.inspect(HOST);assertTrue(handshake.await(2,TimeUnit.SECONDS));
                CompletableFuture<Void> consumed=check.result.thenAccept(result->{callbackStarted.countDown();synchronized(preferences){backend.settings();backend.context=null;inspector.invalidate();}callback.countDown();});
                Thread writer=new Thread(()->{try{assertTrue(finalSettingsRead.await(2,TimeUnit.SECONDS));synchronized(preferences){writerHolding.countDown();assertTrue(callbackStarted.await(2,TimeUnit.SECONDS));backend.context=null;inspector.invalidate();}}catch(Throwable failure){writerFailure.set(failure);}},"inspection-setting-writer");writer.setDaemon(true);writer.start();release.countDown();
                assertTrue(callback.await(2,TimeUnit.SECONDS));consumed.get(2,TimeUnit.SECONDS);writer.join(2000);assertFalse(writer.isAlive());assertNull(writerFailure.get());
            }finally{release.countDown();}
        }
    }
    @Test public void displayedOrCopiedObservationMustMatchCurrentRevisionAndEngine()throws Exception{
        try(ProxyFixture proxy=new ProxyFixture(true)){
            Backend backend=new Backend(proxy.port());
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,time)->{backend.response=response(record(socket.getLocalPort(),backend.context,new JSONArray().put("DIRECT")));return ()->{};},3000)){
                AndroidRouteInspector.Result result=inspector.inspect(HOST).result.get(2,TimeUnit.SECONDS);
                assertTrue(RouteInspectorDialog.displayable(inspector,result,true));assertFalse(RouteInspectorDialog.displayable(inspector,result,false));
                AndroidRouteInspector.Context old=backend.context;
                backend.context=new AndroidRouteInspector.Context(old.owner,old.profile,old.selection,old.port,old.selected,old.rules,old.savedRules,1);
                assertFalse("Odd in-flight revision cannot authorize UI",RouteInspectorDialog.displayable(inspector,result,true));
                backend.context=new AndroidRouteInspector.Context(old.owner,old.profile,old.selection,old.port,old.selected,old.rules,old.savedRules,2);
                assertFalse("Same rule text with a newer committed revision is stale",RouteInspectorDialog.displayable(inspector,result,true));
                inspector.close();assertFalse(inspector.isCurrent(result));
            }
        }
    }
    private static final class ProxyFixture implements AutoCloseable {
        final ServerSocket listener;final ExecutorService workers=Executors.newCachedThreadPool();final Set<Socket> clients=ConcurrentHashMap.newKeySet();final CountDownLatch request=new CountDownLatch(1),closedByClient=new CountDownLatch(1);final AtomicInteger sourcePort=new AtomicInteger();volatile boolean stopped;
        ProxyFixture(boolean reply)throws Exception{this(reply,null);}
        ProxyFixture(boolean reply,SSLContext tls)throws Exception{
            ServerSocket candidate;do{candidate=new ServerSocket(0,8,InetAddress.getByName("127.0.0.1"));if(!AndroidRouteInspector.validPort(candidate.getLocalPort()))candidate.close();}while(candidate.isClosed());listener=candidate;listener.setSoTimeout(1000);
            workers.execute(()->{while(!stopped)try{Socket client=listener.accept();clients.add(client);workers.execute(()->serve(client,reply,tls));}catch(SocketTimeoutException again){}catch(IOException closed){if(!stopped)throw new UncheckedIOException(closed);}});
        }
        int port(){return listener.getLocalPort();}
        void serve(Socket socket,boolean reply,SSLContext tls){try(Socket client=socket){client.setSoTimeout(5000);InputStream input=client.getInputStream();int matched=0,b,count=0;byte[] end={'\r','\n','\r','\n'};while(matched<4&&(b=input.read())!=-1){if(++count>8192)throw new IOException("fixture bound");matched=b==end[matched]?matched+1:b=='\r'?1:0;}if(matched<4)return;sourcePort.set(client.getPort());request.countDown();if(reply){client.getOutputStream().write("HTTP/1.1 200 Connection established\r\n\r\n".getBytes(StandardCharsets.US_ASCII));client.getOutputStream().flush();}if(tls!=null){try(SSLSocket stream=(SSLSocket)tls.getSocketFactory().createSocket(client,HOST,443,true)){stream.setUseClientMode(false);stream.startHandshake();}}else if(input.read()==-1)closedByClient.countDown();}catch(IOException expected){}finally{clients.remove(socket);}}
        public void close()throws Exception{stopped=true;listener.close();for(Socket socket:clients)socket.close();workers.shutdownNow();assertTrue(workers.awaitTermination(2,TimeUnit.SECONDS));}
    }
}
