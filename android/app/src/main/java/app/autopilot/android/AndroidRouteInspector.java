package app.autopilot.android;

import org.json.*;
import javax.net.ssl.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;

/** Observes one owned, fresh core connection. Never changes routing or closes user connections. */
public final class AndroidRouteInspector implements AutoCloseable {
    static final String INBOUND="autopilot-route-inspector";
    public static final String SCOPE="Fresh core connection from Autopilot's excluded UID through its loopback listener. Other apps' Android TUN paths are not tested.";
    static final long DEADLINE_MS=8000;
    interface Backend {
        Context context();
        JSONObject settings();
        JSONObject connections(long timeoutMillis)throws Exception;
        default void diagnostic(String phase,String code,long at){}
    }
    interface Tls { Closeable connect(Socket socket,String host,int timeoutMillis)throws Exception; }
    /** Accepted native profile and selected outbound, captured on the engine controller. */
    static final class Context {
        final Object owner;final long profile,selection,settingsRevision;final int port;final String selected,rules,savedRules;
        Context(Object owner,long profile,long selection,int port,String selected,String rules,String savedRules){
            this(owner,profile,selection,port,selected,rules,savedRules,0);
        }
        Context(Object owner,long profile,long selection,int port,String selected,String rules,String savedRules,long settingsRevision){this.owner=owner;this.profile=profile;this.selection=selection;this.port=port;this.selected=selected;this.rules=rules;this.savedRules=savedRules;this.settingsRevision=settingsRevision;}
        boolean same(Context value){return value!=null&&owner==value.owner&&profile==value.profile&&selection==value.selection&&settingsRevision==value.settingsRevision&&(settingsRevision&1)==0&&port==value.port&&selected.equals(value.selected)&&rules.equals(value.rules)&&savedRules.equals(value.savedRules);}
    }
    public static final class Result {
        public final String domain,actual,expected;public final boolean matches;public final long checkedAt;
        private final Context context;
        Result(String domain,String actual,String expected,long at,Context context){this.domain=domain;this.actual=actual;this.expected=expected;this.matches=actual.equals(expected);this.checkedAt=at;this.context=context;}
        /** Safe to copy into diagnostics: no domain, addresses, route payload or provider/node names. */
        public String safeReport(){return "Website route: actual="+actual+" expected="+expected+" matches="+matches+" checkedAt="+checkedAt+"\n"+SCOPE;}
    }
    public static final class Failure extends IOException {
        public final String code;
        Failure(String code){super(message(code));this.code=code;}
    }
    public final class Check implements AutoCloseable {
        public final CompletableFuture<Result> result=new CompletableFuture<>();
        private final Context context;private final String domain,expected;
        private volatile Socket socket;private volatile String phase="connecting";private volatile boolean resolved;private ScheduledFuture<?> deadline;
        Check(Context context,String domain,String expected){this.context=context;this.domain=domain;this.expected=expected;}
        public void cancel(){abort(this,"CHECK_CANCELLED");}
        @Override public void close(){cancel();}
    }
    private final Backend backend;private final Tls tls;private final long timeoutMillis;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final ScheduledExecutorService deadlines=Executors.newSingleThreadScheduledExecutor();
    private final Object lock=new Object();private Check active;private boolean closed;
    AndroidRouteInspector(Backend backend){this(backend,AndroidRouteInspector::trustedTls,DEADLINE_MS);}
    AndroidRouteInspector(Backend backend,Tls tls,long timeoutMillis){this.backend=backend;this.tls=tls;this.timeoutMillis=timeoutMillis;}
    public Check inspect(String domain){
        // AutopilotApp settings/log methods share its preference monitor. Never call them
        // under this lock: setSettings synchronously invalidates the inspector itself.
        Context context=backend.context();JSONObject settings=backend.settings();String expected=expected(settings,domain);
        Check check=new Check(context,domain,expected);String unavailable;
        synchronized(lock){
            unavailable=closed?"CHECK_STOPPED":active!=null?"CHECK_BUSY":expected==null?"SAVED_RULE_REQUIRED":context==null||!validPort(context.port)?"LISTENER_UNAVAILABLE":!context.same(backend.context())||!context.savedRules.equals(savedRules(settings))?"ROUTING_CHANGED":null;
            if(unavailable==null){
                active=check;
                try{check.deadline=deadlines.schedule(()->abort(check,"CHECK_TIMEOUT"),timeoutMillis,TimeUnit.MILLISECONDS);worker.execute(()->run(check));}
                catch(RejectedExecutionException rejected){unavailable="CHECK_STOPPED";active=null;}
            }
        }
        if(unavailable!=null)abort(check,unavailable);else backend.diagnostic("connecting","CHECK_STARTED",System.currentTimeMillis());
        return check;
    }
    private void run(Check check){
        long until=System.nanoTime()+TimeUnit.MILLISECONDS.toNanos(timeoutMillis);
        try(Socket socket=new Socket()){
            synchronized(lock){if(check.resolved)return;check.socket=socket;}
            requireCurrent(check);
            socket.connect(new InetSocketAddress("127.0.0.1",check.context.port),remaining(until));socket.setSoTimeout(remaining(until));
            int sourcePort=socket.getLocalPort();
            String request="CONNECT "+check.domain+":443 HTTP/1.1\r\nHost: "+check.domain+":443\r\n\r\n";
            socket.getOutputStream().write(request.getBytes(StandardCharsets.US_ASCII));socket.getOutputStream().flush();
            readConnect(socket.getInputStream());requireCurrent(check);check.phase="tls";
            // A normal, trusted TLS handshake dispatches lazy CONNECT without a website HTTP request or cookies.
            try(Closeable stream=tls.connect(socket,check.domain,remaining(until))){
                requireCurrent(check);check.phase="observing";String actual=null;
                for(int attempt=0;attempt<3;attempt++){
                    requireCurrent(check);
                    try{actual=route(backend.connections(remaining(until)),check.domain,sourcePort,check.context);break;}
                    catch(Failure failure){if(!"CONNECTION_NOT_FOUND".equals(failure.code)||attempt==2)throw failure;Thread.sleep(Math.min(60,remaining(until)));}
                }
                requireCurrent(check);Result result;
                synchronized(lock){requireContext(check);result=new Result(check.domain,actual,check.expected,System.currentTimeMillis(),check.context);check.resolved=true;}
                check.result.complete(result);backend.diagnostic("complete",result.matches?"ROUTE_MATCH":"ROUTE_MISMATCH",result.checkedAt);
            }
        }catch(Throwable failure){
            String code=failure instanceof Failure?((Failure)failure).code:failure instanceof SSLException||failure instanceof java.security.GeneralSecurityException?"TLS_UNTRUSTED":failure instanceof SocketTimeoutException||failure instanceof TimeoutException?"CHECK_TIMEOUT":failure instanceof InterruptedException?"CHECK_CANCELLED":"connecting".equals(check.phase)?"LISTENER_UNAVAILABLE":"CONNECTION_UNAVAILABLE";
            abort(check,code);
        }finally{
            synchronized(lock){check.socket=null;if(check.deadline!=null)check.deadline.cancel(false);if(active==check)active=null;}
        }
    }
    private void requireCurrent(Check check)throws Failure{
        if(!check.context.savedRules.equals(savedRules(backend.settings())))throw new Failure("ROUTING_CHANGED");requireContext(check);
    }
    /** Observations are immutable history. Consumers revalidate before presenting one as current. */
    public boolean isCurrent(Result result){
        synchronized(lock){if(closed)return false;}
        if(result==null||!result.context.same(backend.context()))return false;
        return result.context.savedRules.equals(savedRules(backend.settings()))&&result.context.same(backend.context());
    }
    // Backend.context is an immutable volatile engine snapshot, with no preference/log monitor.
    private void requireContext(Check check)throws Failure{if(check.resolved)throw new Failure("CHECK_CANCELLED");if(!check.context.same(backend.context()))throw new Failure("ROUTING_CHANGED");}
    /** Called synchronously before a profile, selector, saved rule or engine lifecycle mutation. */
    void invalidate(){Check check;synchronized(lock){check=active;}if(check!=null)abort(check,"ROUTING_CHANGED");}
    private void abort(Check check,String code){
        boolean changed;Socket socket;
        synchronized(lock){changed=!check.resolved;check.resolved=true;socket=check.socket;}
        if(socket!=null)try{socket.close();}catch(IOException ignored){}
        if(changed){check.result.completeExceptionally(new Failure(code));backend.diagnostic(check.phase,code,System.currentTimeMillis());}
    }
    @Override public void close(){Check check;synchronized(lock){if(closed)return;closed=true;check=active;}if(check!=null)abort(check,"CHECK_STOPPED");worker.shutdownNow();deadlines.shutdownNow();}
    static boolean validPort(int port){return port>=1024&&port<=65535&&(port<27000||port>28999);}
    static String savedRules(JSONObject settings){return new JSONArray().put(settings.optJSONArray("directDomains")).put(settings.optJSONArray("proxyDomains")).put(settings.optBoolean("globalMode")).toString();}
    private static String expected(JSONObject settings,String domain){
        if(domain==null||!domain.equals(ProductSettings.domain(domain)))return null;
        if(ProductSettings.strings(settings.optJSONArray("directDomains")).contains(domain))return "DIRECT";
        return ProductSettings.strings(settings.optJSONArray("proxyDomains")).contains(domain)?"VPN":null;
    }
    static int remaining(long deadline)throws SocketTimeoutException{long left=TimeUnit.NANOSECONDS.toMillis(deadline-System.nanoTime());if(left<=0)throw new SocketTimeoutException();return (int)Math.min(Integer.MAX_VALUE,Math.max(1,left));}
    static void readConnect(InputStream input)throws IOException{
        ByteArrayOutputStream header=new ByteArrayOutputStream();byte[] end={'\r','\n','\r','\n'};int matched=0;
        while(matched<4){int b=input.read();if(b<0||header.size()>=8192)throw new Failure("CONNECT_INVALID");header.write(b);matched=b==end[matched]?matched+1:b=='\r'?1:0;}
        if(!header.toString(StandardCharsets.US_ASCII.name()).matches("(?s)^HTTP/1\\.[01] 200(?: |\\r).*"))throw new Failure("CONNECT_REFUSED");
    }
    static SSLSocket trustedTls(Socket socket,String host,int timeout)throws Exception{
        SSLSocket tls=(SSLSocket)((SSLSocketFactory)SSLSocketFactory.getDefault()).createSocket(socket,host,443,true);
        try{
            tls.setSoTimeout(timeout);SSLParameters parameters=tls.getSSLParameters();parameters.setEndpointIdentificationAlgorithm("HTTPS");parameters.setServerNames(Collections.singletonList(new SNIHostName(host)));tls.setSSLParameters(parameters);tls.startHandshake();return tls;
        }catch(Exception failure){try{tls.close();}catch(IOException ignored){}throw failure;}
    }
    /** Pinned libmihomo v0.3.11 getConnections data is a JSON STRING; ports are decimal STRINGS. */
    static String route(JSONObject response,String domain,int sourcePort,Context context)throws Failure{
        try{
            if(!"getConnections".equals(response.opt("method"))||!(response.opt("code") instanceof Number)||((Number)response.get("code")).doubleValue()!=0||!(response.opt("data") instanceof String))throw new Failure("CORE_RESPONSE_INVALID");
            String raw=response.getString("data");if(raw.length()>8*1024*1024)throw new Failure("CORE_RESPONSE_INVALID");
            JSONArray connections=new JSONObject(raw).getJSONArray("connections");if(connections.length()>100000)throw new Failure("CORE_RESPONSE_INVALID");
            JSONObject found=null;
            for(int i=0;i<connections.length();i++){
                JSONObject row=connections.optJSONObject(i);if(row==null)continue;JSONObject metadata=row.optJSONObject("metadata");if(metadata==null)continue;
                if(!domain.equals(metadata.opt("host"))||!Integer.toString(sourcePort).equals(metadata.opt("sourcePort")))continue;
                if(!"127.0.0.1".equals(metadata.opt("sourceIP"))||!INBOUND.equals(metadata.opt("inboundName"))||!Integer.toString(context.port).equals(metadata.opt("inboundPort"))||!"tcp".equals(metadata.opt("network")))continue;
                if(found!=null)throw new Failure("CONNECTION_AMBIGUOUS");found=row;
            }
            if(found==null)throw new Failure("CONNECTION_NOT_FOUND");
            // Only the socket's matched record is inspected; unrelated native records may have other shapes.
            string(found,"id",128,false);string(found,"rule",128,false);string(found,"rulePayload",1024,true);
            JSONArray chains=found.getJSONArray("chains");
            if(chains.length()==1&&"DIRECT".equals(chains.opt(0)))return "DIRECT";
            if(chains.length()==2&&context.selected.equals(chains.opt(0))&&"AUTOPILOT".equals(chains.opt(1))&&!Set.of("DIRECT","REJECT","AUTOPILOT").contains(context.selected))return "VPN";
            throw new Failure("ROUTE_UNKNOWN");
        }catch(Failure failure){throw failure;}catch(Exception failure){throw new Failure("CORE_RESPONSE_INVALID");}
    }
    private static String string(JSONObject object,String key,int limit,boolean empty)throws Exception{Object value=object.get(key);if(!(value instanceof String)||((String)value).length()>limit||!empty&&((String)value).isEmpty()||((String)value).chars().anyMatch(c->c<32||c==127))throw new Failure("CORE_RESPONSE_INVALID");return (String)value;}
    public static String message(String code){
        switch(code){
            case "CHECK_BUSY":return "A website route check is already running.";
            case "SAVED_RULE_REQUIRED":return "Choose an existing saved website rule.";
            case "ROUTING_CHANGED":return "Routing changed during the check. Run a fresh check.";
            case "CHECK_CANCELLED":return "Website route check cancelled.";
            case "CHECK_STOPPED":return "The VPN or route inspector stopped.";
            case "LISTENER_UNAVAILABLE":return "Start VPN with an accepted profile before checking. The diagnostic listener is unavailable.";
            case "CHECK_TIMEOUT":return "The website connection could not be verified before the deadline.";
            case "TLS_UNTRUSTED":return "The website TLS connection could not be verified. No route verdict is available.";
            case "CONNECTION_NOT_FOUND":return "The core did not report this fresh connection. No route verdict is available.";
            case "CONNECTION_AMBIGUOUS":return "The core returned ambiguous connection metadata. No route verdict is available.";
            case "ROUTE_UNKNOWN":return "The observed native route could not be classified.";
            default:return "The website connection or native response could not be verified. No route verdict is available.";
        }
    }
}
