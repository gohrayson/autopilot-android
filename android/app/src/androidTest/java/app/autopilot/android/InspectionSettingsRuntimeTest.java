package app.autopilot.android;

import android.app.Instrumentation;
import android.content.*;
import android.os.Bundle;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.*;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

/** Actual Application setter/SharedPreferences event order; synthetic owned socket/native record. */
@RunWith(AndroidJUnit4.class)
public final class InspectionSettingsRuntimeTest {
    @Test(timeout=45000) public void actualSettingsSetterInvalidatesBeforePreferenceEventAndUiDelivery()throws Exception{
        Instrumentation instrumentation=InstrumentationRegistry.getInstrumentation();Context context=instrumentation.getTargetContext();AutopilotApp app=(AutopilotApp)context.getApplicationContext();
        assertNull("Disposable account-free emulator",app.engine);assertTrue(app.providers.nodes().isEmpty());
        JSONObject original=app.settings();SharedPreferences preferences=context.getSharedPreferences("preferences",Context.MODE_PRIVATE);
        SharedPreferences.OnSharedPreferenceChangeListener[] listener={null};ExecutorService origin=Executors.newSingleThreadExecutor();
        try(ServerSocket server=openFixture()){
            assertTrue("Owned loopback fixture must avoid node listener range",AndroidRouteInspector.validPort(server.getLocalPort()));
            app.setSettings(new JSONObject().put("directDomains",new JSONArray().put("revision.example")).put("proxyDomains",new JSONArray()));
            long captured=app.inspectionSettingsRevision();assertEquals(0,captured&1);
            AndroidRouteInspector.Context accepted=new AndroidRouteInspector.Context(app,1,1,server.getLocalPort(),"Synthetic VPN","synthetic rules",AndroidRouteInspector.savedRules(app.settings()),captured);
            AtomicReference<JSONObject> response=new AtomicReference<>();
            AndroidRouteInspector.Backend backend=new AndroidRouteInspector.Backend(){
                public AndroidRouteInspector.Context context(){long revision=app.inspectionSettingsRevision();return revision==captured&&(revision&1)==0?accepted:null;}
                public JSONObject settings(){return app.settings();}
                public JSONObject connections(long timeout){return response.get();}
            };
            Future<?> served=origin.submit(()->{try(Socket socket=server.accept()){
                socket.setSoTimeout(5000);InputStream input=socket.getInputStream();byte[] end={'\r','\n','\r','\n'};int matched=0,total=0,b;
                while(matched<4&&(b=input.read())!=-1){if(++total>8192)throw new IOException("fixture bound");matched=b==end[matched]?matched+1:b=='\r'?1:0;}
                socket.getOutputStream().write("HTTP/1.1 200 Connection established\r\n\r\n".getBytes(StandardCharsets.US_ASCII));socket.getOutputStream().flush();while(input.read()!=-1){}
            }catch(IOException failure){throw new UncheckedIOException(failure);}});
            try(AndroidRouteInspector inspector=new AndroidRouteInspector(backend,(socket,host,timeout)->{
                JSONObject row=new JSONObject().put("id","synthetic-revision-connection").put("rule","DomainSuffix").put("rulePayload",host).put("chains",new JSONArray().put("DIRECT"))
                    .put("metadata",new JSONObject().put("host",host).put("sourcePort",Integer.toString(socket.getLocalPort())).put("sourceIP","127.0.0.1").put("inboundName",AndroidRouteInspector.INBOUND).put("inboundPort",Integer.toString(server.getLocalPort())).put("network","tcp"));
                response.set(new JSONObject().put("method","getConnections").put("code",0).put("data",new JSONObject().put("connections",new JSONArray().put(row)).toString()));return ()->{};
            },5000)){
                AndroidRouteInspector.Result result=inspector.inspect("revision.example").result.get(5,TimeUnit.SECONDS);assertTrue(inspector.isCurrent(result));
                AtomicLong eventRevision=new AtomicLong(-1);AtomicBoolean oldSettings=new AtomicBoolean(),staleRejected=new AtomicBoolean();
                listener[0]=(prefs,key)->{if("productSettings".equals(key)&&eventRevision.compareAndSet(-1,app.inspectionSettingsRevision())){oldSettings.set(ProductSettings.strings(app.settings().optJSONArray("directDomains")).contains("revision.example"));staleRejected.set(!RouteInspectorDialog.displayable(inspector,result,true));}};
                preferences.registerOnSharedPreferenceChangeListener(listener[0]);
                JSONObject proxy=new JSONObject().put("directDomains",new JSONArray()).put("proxyDomains",new JSONArray().put("revision.example"));
                instrumentation.runOnMainSync(()->app.setSettings(proxy));instrumentation.waitForIdleSync();
                assertTrue("Actual commit event observed",eventRevision.get()>=0);assertEquals("Revision invalidates before persisted-setting event",1,eventRevision.get()&1);assertTrue("Published settings swap follows commit event",oldSettings.get());assertTrue(staleRejected.get());
                assertEquals("Setter leaves a committed even revision",0,app.inspectionSettingsRevision()&1);assertTrue(app.inspectionSettingsRevision()>captured);
                instrumentation.runOnMainSync(()->assertFalse("Main-thread UI cannot present stale observation",RouteInspectorDialog.displayable(inspector,result,true)));
                served.get(5,TimeUnit.SECONDS);
                String receipt="ANDROID_INSPECTION_SETTINGS_ACCEPTED actualSetter=true oddAtPreferenceEvent=true oldSettingsAtPreferenceEvent=true currentGuardRejected=true mainThreadUiGuard=true evenAfterCommit=true syntheticNativeRecord=true noProviderRequests=true";
                System.out.println(receipt);Bundle status=new Bundle();status.putString("stream",receipt+"\n");instrumentation.sendStatus(2,status);
            }
        }finally{
            if(listener[0]!=null)preferences.unregisterOnSharedPreferenceChangeListener(listener[0]);app.setSettings(original);origin.shutdownNow();assertTrue(origin.awaitTermination(5,TimeUnit.SECONDS));
        }
    }
    private static ServerSocket openFixture()throws IOException{for(int i=0;i<16;i++){ServerSocket server=new ServerSocket(0,1,InetAddress.getByName("127.0.0.1"));if(AndroidRouteInspector.validPort(server.getLocalPort()))return server;server.close();}throw new IOException("No owned diagnostic fixture port");}
}
