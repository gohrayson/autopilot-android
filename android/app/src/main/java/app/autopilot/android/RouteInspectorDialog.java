package app.autopilot.android;

import android.app.*;
import android.content.*;
import android.os.Bundle;
import android.widget.TextView;
import org.json.JSONObject;
import java.text.DateFormat;
import java.util.*;
import java.util.concurrent.CompletionException;

/** Saved rules only; no arbitrary URL input and no inferred success fallback. */
public final class RouteInspectorDialog {
    public static void show(Activity activity,AutopilotApp app){
        JSONObject settings=app.settings();List<String> domains=new ArrayList<>();List<String> labels=new ArrayList<>();
        for(String key:List.of("directDomains","proxyDomains"))for(String domain:ProductSettings.strings(settings.optJSONArray(key))){domains.add(domain);labels.add(domain+(key.equals("directDomains")?" · current rule DIRECT":" · current rule VPN"));}
        if(domains.isEmpty()){
            new AlertDialog.Builder(activity).setTitle("Check website route").setMessage("Save a direct or VPN website rule first.\n\n"+AndroidRouteInspector.SCOPE).setPositiveButton("Close",null).show();return;
        }
        android.content.SharedPreferences display=app.getSharedPreferences("dashboard-display",Context.MODE_PRIVATE);
        int[] selected={Math.max(0,domains.indexOf(display.getString("inspectorDomain","")))};
        new AlertDialog.Builder(activity).setTitle("Check website route")
            .setSingleChoiceItems(labels.toArray(new String[0]),selected[0],(dialog,index)->{selected[0]=index;display.edit().putString("inspectorDomain",domains.get(index)).apply();})
            .setMessage(null).setPositiveButton("Check",(dialog,which)->{display.edit().putString("inspectorDomain",domains.get(selected[0])).apply();check(activity,app,domains.get(selected[0]));})
            .setNegativeButton("Cancel",null).show();
    }
    private static void check(Activity activity,AutopilotApp app,String domain){
        VpnEngine engine=app.engine;
        if(engine==null){new AlertDialog.Builder(activity).setTitle("Website route unavailable").setMessage(AndroidRouteInspector.message("LISTENER_UNAVAILABLE")+"\n\n"+AndroidRouteInspector.SCOPE).setPositiveButton("Close",null).show();return;}
        AndroidRouteInspector.Check check=engine.routeInspector().inspect(domain);
        TextView content=new TextView(activity);int padding=(int)(20*activity.getResources().getDisplayMetrics().density);content.setPadding(padding,padding,padding,padding);content.setTextSize(15);content.setTextColor(0xffd8e7eb);
        content.setText(domain+"\n\nChecking a fresh trusted TLS connection…\n\n"+AndroidRouteInspector.SCOPE);
        AlertDialog dialog=new AlertDialog.Builder(activity).setTitle("Website route").setView(content).setPositiveButton("Close",null).setNeutralButton("Copy safe report",null).create();
        String[] report={"Website route: pending\n"+AndroidRouteInspector.SCOPE};
        AndroidRouteInspector.Result[] observed={null};
        Runnable stale=()->{
            if(observed[0]==null||displayable(engine.routeInspector(),observed[0],app.engine==engine))return;
            observed[0]=null;report[0]="Website route: ROUTING_CHANGED checkedAt="+System.currentTimeMillis()+"\n"+AndroidRouteInspector.SCOPE;
            content.setText(domain+"\n\n"+AndroidRouteInspector.message("ROUTING_CHANGED")+"\n\n"+AndroidRouteInspector.SCOPE);
            if(dialog.isShowing())dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setEnabled(true);
        };
        Application.ActivityLifecycleCallbacks lifecycle=new Application.ActivityLifecycleCallbacks(){
            public void onActivityStopped(Activity stopped){if(stopped==activity){check.cancel();dialog.dismiss();}}
            public void onActivityDestroyed(Activity destroyed){if(destroyed==activity){check.cancel();dialog.dismiss();}}
            public void onActivityCreated(Activity a,Bundle state){}public void onActivityStarted(Activity a){}public void onActivityResumed(Activity a){}public void onActivityPaused(Activity a){}public void onActivitySaveInstanceState(Activity a,Bundle state){}
        };
        dialog.setOnDismissListener(ignored->{check.cancel();app.unlisten(stale);app.unregisterActivityLifecycleCallbacks(lifecycle);});
        app.listen(stale);app.registerActivityLifecycleCallbacks(lifecycle);dialog.show();
        dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setEnabled(false);
        dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener(view->{stale.run();ClipboardManager clipboard=(ClipboardManager)activity.getSystemService(Context.CLIPBOARD_SERVICE);if(clipboard!=null)clipboard.setPrimaryClip(ClipData.newPlainText("Autopilot website route",report[0]));});
        check.result.whenComplete((result,failure)->activity.runOnUiThread(()->{
            if(!dialog.isShowing()||activity.isFinishing()||activity.isDestroyed())return;
            if(failure==null&&displayable(engine.routeInspector(),result,app.engine==engine)){
                observed[0]=result;
                report[0]=result.safeReport();
                content.setText(result.domain+"\n\nObserved route: "+result.actual+"\nSaved rule at check: "+result.expected+"\n"+(result.matches?"Observed route matches saved rule":"Observed route differs from saved rule")+"\nChecked: "+DateFormat.getDateTimeInstance().format(new Date(result.checkedAt))+"\n\n"+AndroidRouteInspector.SCOPE);
            }else{
                Throwable cause=failure;while(cause instanceof CompletionException&&cause.getCause()!=null)cause=cause.getCause();
                String code=failure==null?"ROUTING_CHANGED":cause instanceof AndroidRouteInspector.Failure?((AndroidRouteInspector.Failure)cause).code:"CONNECTION_UNAVAILABLE";
                long at=System.currentTimeMillis();report[0]="Website route: "+code+" checkedAt="+at+"\n"+AndroidRouteInspector.SCOPE;
                content.setText(domain+"\n\n"+AndroidRouteInspector.message(code)+"\nChecked: "+DateFormat.getDateTimeInstance().format(new Date(at))+"\n\n"+AndroidRouteInspector.SCOPE);
            }
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setEnabled(true);
        }));
    }
    static boolean displayable(AndroidRouteInspector inspector,AndroidRouteInspector.Result result,boolean sameEngine){return sameEngine&&inspector.isCurrent(result);}
    private RouteInspectorDialog(){}
}
