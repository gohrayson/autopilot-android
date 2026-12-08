package app.autopilot.android;

import android.content.Context;
import android.net.*;
import android.os.*;
import androidx.test.platform.app.InstrumentationRegistry;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.github.oviron.libmihomo.*;
import org.json.*;
import org.junit.*;
import org.junit.runner.RunWith;
import javax.net.ssl.SSLSocket;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

/** Owned offline TLS origin via adb reverse; disposable emulator and isolated native profile. */
@RunWith(AndroidJUnit4.class)
public final class RouteInspectorRuntimeTest {
    private static final String HOST="route.autopilot.example",UNTRUSTED="untrusted-route.autopilot.example",NODE="Fixture route SOCKS";
    private final AtomicLong ids=new AtomicLong();
    @Test(timeout=150000) public void actualPinnedCoreObservesDirectVpnRulesChangeAndOwnedUidPath()throws Exception{
        assertTrue("Standalone disposable-emulator runner must provide the owned loopback TLS origin", "true".equals(InstrumentationRegistry.getArguments().getString("routeInspectorOwned")));
        Context context=InstrumentationRegistry.getInstrumentation().getTargetContext();AutopilotApp app=(AutopilotApp)context.getApplicationContext();
        assertNull("Never replace a live user engine",app.engine);assertTrue("Fixture requires empty disposable profile",app.providers.nodes().isEmpty());
        assertFalse("Fixture must not start or resume user VPN intent",app.vpnWanted());
        ConnectivityManager connectivity=(ConnectivityManager)context.getSystemService(Context.CONNECTIVITY_SERVICE);
        for(Network network:connectivity.getAllNetworks()){NetworkCapabilities capabilities=connectivity.getNetworkCapabilities(network);assertTrue("Disposable native-only fixture requires no active VPN",capabilities==null||!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_VPN));}
        assertEquals(context.getApplicationInfo().uid,android.os.Process.myUid());
        assertTrue(AndroidRouting.appPlan(app.settings(),context.getPackageName()).packages.contains(context.getPackageName()));
        File home=new File(context.getFilesDir(),"route-inspector-native-"+Long.toUnsignedString(System.nanoTime()));assertTrue(home.mkdir());boolean loaded=false;
        try(SocksFixture socks=new SocksFixture()){
            FixtureBackend backend=new FixtureBackend();
            Node node=new Node(new JSONObject().put("name",NODE).put("type","socks5").put("server","127.0.0.1").put("port",socks.listener.getLocalPort()).put("udp",false),"import","MY");
            Clash.INSTANCE.load(context.getApplicationInfo().nativeLibraryDir);Clash.INSTANCE.assertReady();loaded=true;
            backend.settings=ProductSettings.merge(null,new JSONObject().put("directDomains",new JSONArray().put(HOST).put(UNTRUSTED)).put("proxyDomains",new JSONArray()));
            install(context,home,node,backend,1);
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend)){
                assertFailure("TLS_UNTRUSTED",start(inspector,UNTRUSTED));assertEquals("No native route query before trusted TLS",0,backend.reads.get());
                AndroidRouteInspector.Result direct=start(inspector,HOST).result.get(12,TimeUnit.SECONDS);
                assertEquals("DIRECT",direct.actual);assertEquals("DIRECT",direct.expected);assertTrue(direct.matches);assertEquals(0,socks.sessions.get());
                assertOwnedRecord(backend.last,backend.context,"DIRECT");
                // A second, independent trusted connection must survive cancellation of the inspector's socket.
                try(Socket other=new Socket()){
                    other.connect(new InetSocketAddress("127.0.0.1",backend.context.port),5000);other.setSoTimeout(5000);
                    other.getOutputStream().write(("CONNECT "+HOST+":443 HTTP/1.1\r\nHost: "+HOST+":443\r\n\r\n").getBytes(StandardCharsets.US_ASCII));other.getOutputStream().flush();AndroidRouteInspector.readConnect(other.getInputStream());
                    int otherSource=other.getLocalPort();
                    try(SSLSocket trusted=AndroidRouteInspector.trustedTls(other,HOST,5000)){
                        backend.block=true;
                        AndroidRouteInspector.Check stale=start(inspector,HOST);assertTrue("Actual native observation reached the race gate",backend.read.await(10,TimeUnit.SECONDS));
                        backend.settings=ProductSettings.merge(null,new JSONObject().put("directDomains",new JSONArray()).put("proxyDomains",new JSONArray().put(HOST)));
                        inspector.invalidate();assertFailure("ROUTING_CHANGED",stale);backend.release.countDown();
                        JSONObject unchanged=action("getConnections",null,5000);
                        assertEquals("DIRECT",AndroidRouteInspector.route(unchanged,HOST,otherSource,backend.context));assertFalse(other.isClosed());assertFalse(trusted.isClosed());
                    }finally{backend.release.countDown();backend.block=false;}
                }
                backend.context=null;inspector.invalidate();install(context,home,node,backend,2);
                AndroidRouteInspector.Result vpn=start(inspector,HOST).result.get(12,TimeUnit.SECONDS);
                assertEquals("VPN",vpn.actual);assertEquals("VPN",vpn.expected);assertTrue(vpn.matches);assertOwnedRecord(backend.last,backend.context,"VPN");
                assertTrue("Encrypted TLS handshake traversed the selected SOCKS outbound",socks.sessions.get()>0);assertTrue(socks.up.get()>0);assertTrue(socks.down.get()>0);assertNull(socks.failure.get());
                FixtureBackend rejection=new FixtureBackend();rejection.settings=backend.settings;rejection.context=backend.context;rejection.block=true;
                try(AndroidRouteInspector rejecting=new AndroidRouteInspector(rejection)){
                    AndroidRouteInspector.Check stale=start(rejecting,HOST);assertTrue("Actual native observation reached rejection gate",rejection.read.await(10,TimeUnit.SECONDS));
                    rejection.context=null;rejecting.invalidate();assertFailure("ROUTING_CHANGED",stale);
                    action("changeProxy",new JSONObject().put("group-name","AUTOPILOT").put("proxy-name","REJECT").toString(),5000);
                    JSONObject selected=action("getProxies",null,5000);Object raw=selected.get("data");JSONObject proxies=raw instanceof JSONObject?(JSONObject)raw:new JSONObject(String.valueOf(raw));assertEquals("REJECT",proxies.getJSONObject("proxies").getJSONObject("AUTOPILOT").getString("now"));
                    rejection.release.countDown();assertTrue(stale.result.isCompletedExceptionally());
                }finally{rejection.release.countDown();}
                String receipt="ANDROID_ROUTE_INSPECTOR_ACCEPTED pinnedCore=v0.3.11 direct=true vpn=true rulesChangeInvalidates=true unrelatedConnectionPreserved=true exactInboundAndSource=true trustedTls=true untrustedTlsRejected=true ownedOfflineOrigin=true rejectInvalidates=true ownUid="+android.os.Process.myUid()+" loopback=true otherAppTunVerified=false SDK="+Build.VERSION.SDK_INT;
                System.out.println(receipt);Bundle status=new Bundle();status.putString("stream",receipt+"\n");InstrumentationRegistry.getInstrumentation().sendStatus(2,status);
            }finally{backend.release.countDown();}
        }finally{
            if(loaded)try{action("stopListener",null,5000);}finally{Clash.INSTANCE.stopTun();}
            assertEquals(context.getFilesDir().getCanonicalFile(),home.getCanonicalFile().getParentFile());
            try(java.util.stream.Stream<Path> files=Files.walk(home.toPath())){for(Path path:files.sorted(Comparator.reverseOrder()).collect(java.util.stream.Collectors.toList()))Files.deleteIfExists(path);}
        }
    }
    private void install(Context context,File home,Node node,FixtureBackend backend,long generation)throws Exception{
        JSONObject config=VpnEngine.configuration(List.of(node),new HashMap<>(),CoreDnsConfig.DEFAULT,backend.settings,false);int port=VpnEngine.allocateRouteInspectorPort();assertTrue(AndroidRouteInspector.validPort(port));VpnEngine.addRouteInspectorListener(config,port);
        // Both native DIRECT and SOCKS paths resolve solely to the owned adb-reversed loopback origin.
        config.put("hosts",new JSONObject().put(HOST,"127.0.0.1").put(UNTRUSTED,"127.0.0.1"));config.getJSONObject("dns").put("use-hosts",true);
        Files.write(new File(home,"config.yaml").toPath(),CoreConfigEncoding.encode(config));
        CompletableFuture<String> setup=new CompletableFuture<>();Clash.INSTANCE.quickSetup(new JSONObject().put("home-dir",home.getAbsolutePath()).put("version",Build.VERSION.SDK_INT).toString(),new JSONObject().put("selected-map",new JSONObject().put("AUTOPILOT",NODE)).toString(),(InvokeInterface)setup::complete);
        assertEquals("Actual pinned native profile accepted","",setup.get(30,TimeUnit.SECONDS));action("startListener",null,5000);
        backend.context=new AndroidRouteInspector.Context(backend,generation,generation,port,NODE,config.getJSONArray("rules").toString(),AndroidRouteInspector.savedRules(backend.settings));
    }
    private final class FixtureBackend implements AndroidRouteInspector.Backend {
        volatile JSONObject settings,last;volatile AndroidRouteInspector.Context context;volatile boolean block;
        final CountDownLatch read=new CountDownLatch(1),release=new CountDownLatch(1);final AtomicInteger reads=new AtomicInteger();
        public AndroidRouteInspector.Context context(){return context;}public JSONObject settings(){return settings;}
        public JSONObject connections(long timeout)throws Exception{reads.incrementAndGet();JSONObject response=action("getConnections",null,timeout);last=response;if(block){read.countDown();assertTrue("Fixture observation gate bounded",release.await(8,TimeUnit.SECONDS));}return response;}
    }
    private JSONObject action(String method,Object data,long timeout)throws Exception{
        String id="route-native-"+ids.incrementAndGet();CompletableFuture<String> pending=new CompletableFuture<>();JSONObject command=new JSONObject().put("id",id).put("method",method);if(data!=null)command.put("data",data);
        Clash.INSTANCE.invokeAction(command.toString(),(InvokeInterface)pending::complete);JSONObject response=new JSONObject(pending.get(timeout,TimeUnit.MILLISECONDS));assertEquals(id,response.getString("id"));assertEquals(method,response.getString("method"));assertEquals(0,response.getInt("code"));return response;
    }
    private static void assertFailure(String code,AndroidRouteInspector.Check check)throws Exception{try{check.result.get(3,TimeUnit.SECONDS);fail("Late route must not publish");}catch(ExecutionException failure){assertTrue(failure.getCause() instanceof AndroidRouteInspector.Failure);assertEquals(code,((AndroidRouteInspector.Failure)failure.getCause()).code);}}
    private static AndroidRouteInspector.Check start(AndroidRouteInspector inspector,String host)throws Exception{
        long until=System.nanoTime()+TimeUnit.SECONDS.toNanos(2);
        do{AndroidRouteInspector.Check check=inspector.inspect(host);if(!check.result.isCompletedExceptionally())return check;try{check.result.join();}catch(CompletionException failure){if(!(failure.getCause() instanceof AndroidRouteInspector.Failure)||!"CHECK_BUSY".equals(((AndroidRouteInspector.Failure)failure.getCause()).code))return check;}Thread.sleep(10);}while(System.nanoTime()<until);
        throw new AssertionError("Owned previous check did not release its worker");
    }
    private static void assertOwnedRecord(JSONObject response,AndroidRouteInspector.Context context,String actual)throws Exception{
        assertTrue("Pinned bridge data is a nested JSON string",response.get("data") instanceof String);JSONArray rows=new JSONObject(response.getString("data")).getJSONArray("connections");boolean found=false;
        for(int i=0;i<rows.length();i++){JSONObject row=rows.getJSONObject(i),metadata=row.getJSONObject("metadata");if(!AndroidRouteInspector.INBOUND.equals(metadata.opt("inboundName"))||!HOST.equals(metadata.opt("host"))||!Integer.toString(context.port).equals(metadata.opt("inboundPort")))continue;assertTrue(metadata.get("sourcePort") instanceof String);assertTrue(metadata.get("inboundPort") instanceof String);assertEquals("127.0.0.1",metadata.getString("sourceIP"));assertEquals("tcp",metadata.getString("network"));assertEquals(actual,AndroidRouteInspector.route(response,HOST,Integer.parseInt(metadata.getString("sourcePort")),context));found=true;}
        assertTrue("Actual owned named listener record",found);
    }
    private static final class SocksFixture implements AutoCloseable {
        final ServerSocket listener=new ServerSocket(0,8,InetAddress.getByName("127.0.0.1"));final ExecutorService workers=Executors.newCachedThreadPool();final Set<Socket> sockets=ConcurrentHashMap.newKeySet();final AtomicInteger sessions=new AtomicInteger();final AtomicLong up=new AtomicLong(),down=new AtomicLong();final AtomicReference<Throwable> failure=new AtomicReference<>();volatile boolean closed;
        SocksFixture()throws Exception{listener.setSoTimeout(1000);workers.execute(()->{while(!closed)try{Socket client=listener.accept();sockets.add(client);workers.execute(()->serve(client));}catch(SocketTimeoutException again){}catch(Exception error){if(!closed)failure.compareAndSet(null,error);}});}
        private void serve(Socket client){Socket target=new Socket();sockets.add(target);try{
            client.setSoTimeout(15000);DataInputStream input=new DataInputStream(client.getInputStream());OutputStream output=client.getOutputStream();assertEquals(5,input.readUnsignedByte());int methods=input.readUnsignedByte();for(int i=0;i<methods;i++)input.readUnsignedByte();output.write(new byte[]{5,0});output.flush();assertEquals(5,input.readUnsignedByte());assertEquals(1,input.readUnsignedByte());assertEquals(0,input.readUnsignedByte());int kind=input.readUnsignedByte();String host;
            if(kind==3){byte[] name=new byte[input.readUnsignedByte()];input.readFully(name);host=new String(name,StandardCharsets.US_ASCII);assertEquals(HOST,host);}else{assertEquals(1,kind);byte[] address=new byte[4];input.readFully(address);host=InetAddress.getByAddress(address).getHostAddress();assertEquals("127.0.0.1",host);}
            assertEquals(443,input.readUnsignedShort());target.connect(new InetSocketAddress("127.0.0.1",443),10000);target.setSoTimeout(15000);output.write(new byte[]{5,0,0,1,127,0,0,1,0,0});output.flush();sessions.incrementAndGet();
            Future<?> upstream=workers.submit(()->copy(client,target,up));copy(target,client,down);try{client.close();target.close();upstream.get(3,TimeUnit.SECONDS);}catch(IOException ignored){}
        }catch(Throwable error){if(!closed)failure.compareAndSet(null,error);}finally{try{client.close();target.close();}catch(IOException ignored){}sockets.remove(client);sockets.remove(target);}}
        private void copy(Socket from,Socket to,AtomicLong bytes){try{byte[] buffer=new byte[8192];int read;while((read=from.getInputStream().read(buffer))!=-1){to.getOutputStream().write(buffer,0,read);to.getOutputStream().flush();bytes.addAndGet(read);}}catch(IOException end){}}
        public void close()throws Exception{closed=true;listener.close();for(Socket socket:sockets)socket.close();workers.shutdownNow();assertTrue("Fixture relay threads terminated",workers.awaitTermination(5,TimeUnit.SECONDS));}
    }
}
