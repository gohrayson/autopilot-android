package app.autopilot.android;

import android.app.Instrumentation;
import android.content.*;
import android.graphics.Bitmap;
import android.os.*;
import android.view.*;
import android.view.inspector.WindowInspector;
import android.widget.*;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import androidx.test.platform.app.InstrumentationRegistry;
import org.json.*;
import org.junit.Test;
import org.junit.runner.RunWith;
import java.io.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static org.junit.Assert.*;

/** Disposable, account-free UI fixture. Synthetic display values are not native throughput proof. */
@RunWith(AndroidJUnit4.class)
public final class DashboardRuntimeTest {
    @Test(timeout=90000) public void sixDestinationsMeasuredHistoryAndSavedInputsRemainUsable()throws Exception{
        Instrumentation instrumentation=InstrumentationRegistry.getInstrumentation();Context context=instrumentation.getTargetContext();
        AutopilotApp app=(AutopilotApp)context.getApplicationContext();assertNull("Disposable emulator only",app.engine);assertTrue("Account-free fixture",app.providers.nodes().isEmpty());
        SharedPreferences display=context.getSharedPreferences("dashboard-display",Context.MODE_PRIVATE);
        String destination=display.getString("destination",null),domain=display.getString("inspectorDomain",null);
        JSONObject original=app.settings(),network=app.state().getJSONObject("network");
        boolean automatic=app.updates.automaticChecks(),wifi=app.updates.wifiDownloads(),installs=app.updates.automaticInstalls();MainActivity activity=null;
        try{
            app.updates.preferences(false,wifi,false);
            activity=(MainActivity)instrumentation.startActivitySync(new Intent(context,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));instrumentation.waitForIdleSync();
            MainActivity shown=activity;
            for(NativeDashboardLayout.Destination next:NativeDashboardLayout.Destination.values()){
                instrumentation.runOnMainSync(()->{
                    assertTrue(shown.findViewById(next.navId).performClick());
                    assertTrue(shown.findViewById(next.paneId).isShown());
                    assertEquals(next.label,((TextView)shown.findViewById(R.id.dashboard_title)).getText().toString());
                    for(NativeDashboardLayout.Destination other:NativeDashboardLayout.Destination.values())assertEquals(other==next?View.VISIBLE:View.GONE,shown.findViewById(other.paneId).getVisibility());
                });instrumentation.waitForIdleSync();capture(instrumentation,shown,"dashboard-"+next.name().toLowerCase(java.util.Locale.ROOT)+".png");
            }
            long now=System.currentTimeMillis();NetworkTelemetryState model=new NetworkTelemetryState(null,true);
            model.target(new NetworkTelemetryState.Route(1,1,"synthetic","Synthetic display fixture","MY",39001),1,true);
            model.counters(1,new NetworkTelemetryState.Pair(10,20),new NetworkTelemetryState.Pair(1024,2048),1,now-2000);
            instrumentation.runOnMainSync(()->app.publishNetworkTelemetry(model.json()));
            model.counters(1,new NetworkTelemetryState.Pair(1034,2068),new NetworkTelemetryState.Pair(1024,2048),2001,now);
            instrumentation.runOnMainSync(()->{app.publishNetworkTelemetry(model.json());shown.findViewById(R.id.nav_connection).performClick();});instrumentation.waitForIdleSync();
            assertTrue(app.trafficHistory.read(now).stream().anyMatch(point->Long.valueOf(2048).equals(point.down)));
            AtomicReference<String> description=new AtomicReference<>();instrumentation.runOnMainSync(()->description.set(shown.findViewById(R.id.traffic_history).getContentDescription().toString()));
            assertTrue(description.get().contains("last two minutes"));assertTrue(description.get().contains("Window peak"));assertTrue(description.get().contains("Gaps mean no measurement"));
            showHistoryAfterDraw(instrumentation,shown);
            capture(instrumentation,shown,"dashboard-connection-history.png");
            instrumentation.runOnMainSync(()->{
                shown.findViewById(R.id.nav_protection).performClick();String coverage=((TextView)shown.findViewById(R.id.protection_status)).getText().toString();
                assertTrue(coverage.startsWith("No active VPN interface"));assertTrue(coverage.contains("lockdown status is not verified"));
            });
            app.setSettings(new JSONObject().put("directDomains",new JSONArray().put("first.example")).put("proxyDomains",new JSONArray().put("second.example")));
            instrumentation.runOnMainSync(()->{shown.findViewById(R.id.nav_routing).performClick();shown.findViewById(R.id.route_inspector_action).performClick();});instrumentation.waitForIdleSync();
            instrumentation.runOnMainSync(()->{View window=choiceWindow();ListView list=findList(window);assertNotNull(list);list.performItemClick(list.getChildAt(1),1,list.getItemIdAtPosition(1));window.findViewById(android.R.id.button2).performClick();});instrumentation.waitForIdleSync();
            assertEquals("second.example",display.getString("inspectorDomain",""));
            instrumentation.runOnMainSync(()->shown.findViewById(R.id.route_inspector_action).performClick());instrumentation.waitForIdleSync();
            instrumentation.runOnMainSync(()->{View window=choiceWindow();assertEquals(1,findList(window).getCheckedItemPosition());window.findViewById(android.R.id.button2).performClick();shown.finish();});instrumentation.waitForIdleSync();activity=null;
            activity=(MainActivity)instrumentation.startActivitySync(new Intent(context,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));instrumentation.waitForIdleSync();MainActivity restarted=activity;
            instrumentation.runOnMainSync(()->assertTrue(restarted.findViewById(R.id.view_routing).isShown()));
            assertEquals("ROUTING",display.getString("destination",""));assertNull(app.engine);assertTrue(app.providers.nodes().isEmpty());assertEquals("",app.providerBusy);
            String receipt="ANDROID_DASHBOARD_ACCEPTED sixNativeDestinations=true historySource=NetworkTelemetryState syntheticDisplayFixture=true persistedDestination=true persistedSavedRule=true protectionScopeHonest=true historyGraphVisible=true postScrollDraw=true screenshots=7 noProviderRequests=true noVpnStart=true";
            System.out.println(receipt);Bundle status=new Bundle();status.putString("stream",receipt+"\n");instrumentation.sendStatus(2,status);
        }finally{
            if(activity!=null){MainActivity close=activity;instrumentation.runOnMainSync(close::finish);instrumentation.waitForIdleSync();}
            app.setSettings(original);app.publishNetworkTelemetry(network);app.updates.preferences(automatic,wifi,installs);
            SharedPreferences.Editor edit=display.edit();if(destination==null)edit.remove("destination");else edit.putString("destination",destination);if(domain==null)edit.remove("inspectorDomain");else edit.putString("inspectorDomain",domain);assertTrue(edit.commit());
        }
    }
    private static ListView findList(View view){if(view instanceof ListView)return (ListView)view;if(view instanceof ViewGroup){ViewGroup group=(ViewGroup)view;for(int i=0;i<group.getChildCount();i++){ListView found=findList(group.getChildAt(i));if(found!=null)return found;}}return null;}
    private static View choiceWindow(){for(View root:WindowInspector.getGlobalWindowViews())if(findList(root)!=null&&root.findViewById(android.R.id.button2)!=null)return root;throw new AssertionError("Saved-rule chooser missing");}
    private static void showHistoryAfterDraw(Instrumentation instrumentation,MainActivity activity)throws Exception{
        CountDownLatch drawn=new CountDownLatch(1);
        instrumentation.runOnMainSync(()->{
            View graph=activity.findViewById(R.id.traffic_history);ViewParent ancestor=graph.getParent();
            while(ancestor!=null&&!(ancestor instanceof ScrollView))ancestor=ancestor.getParent();
            assertTrue("Graph belongs to the actual dashboard ScrollView",ancestor instanceof ScrollView);ScrollView scroll=(ScrollView)ancestor;
            android.graphics.Rect target=new android.graphics.Rect(0,0,graph.getWidth(),graph.getHeight());scroll.offsetDescendantRectToMyCoords(graph,target);
            View decor=activity.getWindow().getDecorView();AtomicBoolean observed=new AtomicBoolean();
            decor.getViewTreeObserver().addOnDrawListener(new ViewTreeObserver.OnDrawListener(){
                @Override public void onDraw(){if(!observed.compareAndSet(false,true))return;
                    // Remove after draw dispatch, then wait a following frame so
                    // PixelCopy cannot read the frame from before scrollTo.
                    decor.post(()->{if(decor.getViewTreeObserver().isAlive())decor.getViewTreeObserver().removeOnDrawListener(this);
                        Choreographer.getInstance().postFrameCallback(frame->decor.post(drawn::countDown));});
                }
            });
            scroll.scrollTo(0,target.top-scroll.getPaddingTop());scroll.invalidate();graph.invalidate();
        });
        assertTrue("Actual post-scroll drawing and following frame completed",drawn.await(5,TimeUnit.SECONDS));instrumentation.waitForIdleSync();
        instrumentation.runOnMainSync(()->{
            View graph=activity.findViewById(R.id.traffic_history);android.graphics.Rect visible=new android.graphics.Rect();assertTrue(graph.getGlobalVisibleRect(visible));
            int tolerance=Math.round(2*graph.getResources().getDisplayMetrics().density),minimum=Math.round(170*graph.getResources().getDisplayMetrics().density);
            assertTrue("Graph legend and series have a meaningful viewport",visible.height()>=minimum&&visible.height()>=graph.getHeight()-tolerance);
            assertTrue("Both graph directions fit the viewport",visible.width()>=graph.getWidth()-tolerance);
        });
    }
    private static void capture(Instrumentation instrumentation,MainActivity activity,String name)throws Exception{
        CountDownLatch copied=new CountDownLatch(1);AtomicInteger result=new AtomicInteger(-1);AtomicReference<Bitmap> bitmap=new AtomicReference<>();
        instrumentation.runOnMainSync(()->{View decor=activity.getWindow().getDecorView();Bitmap image=Bitmap.createBitmap(decor.getWidth(),decor.getHeight(),Bitmap.Config.ARGB_8888);bitmap.set(image);PixelCopy.request(activity.getWindow(),image,value->{result.set(value);copied.countDown();},new Handler(Looper.getMainLooper()));});
        try{assertTrue(copied.await(5,TimeUnit.SECONDS));assertEquals(PixelCopy.SUCCESS,result.get());try(FileOutputStream output=new FileOutputStream(new File(activity.getFilesDir(),name))){assertTrue(bitmap.get().compress(Bitmap.CompressFormat.PNG,100,output));}}
        finally{if(copied.getCount()==0&&bitmap.get()!=null)bitmap.get().recycle();}
    }
}
