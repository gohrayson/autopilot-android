package app.autopilot.android;

import org.json.JSONObject;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** A bounded display history of actual AndroidNetworkTelemetry snapshots. No samples are inferred. */
final class TrafficHistory {
    static final long WINDOW_MS=120_000, MAX_GAP_MS=10_000;
    static final int MAX_SAMPLES=120;
    static final class Sample {
        final long at;
        final Long down,up;
        final boolean breakBefore;
        Sample(long at,Long down,Long up,boolean breakBefore){this.at=at;this.down=down;this.up=up;this.breakBefore=breakBefore;}
    }
    private final ArrayList<Sample> samples=new ArrayList<>();
    private long lastAt;
    private Long sessionDown,sessionUp;
    private boolean gap=true,stopped;
    private String phase="idle";

    synchronized void push(JSONObject traffic,long now){
        trim(now);
        phase=traffic==null?"unavailable":traffic.optString("phase","unavailable");
        if(!"available".equals(phase)){
            gap=true;
            if("idle".equals(phase))stopped=true;
            return;
        }
        Long at=integer(traffic,"checkedAt"),down=integer(traffic,"downloadRate"),up=integer(traffic,"uploadRate");
        if(at==null||at<=0||at>now||now-at>WINDOW_MS){gap=true;return;}
        if(at<=lastAt&&!stopped)return; // An old publication cannot masquerade as a counter reset.
        Long nextDown=integer(traffic,"sessionDownload"),nextUp=integer(traffic,"sessionUpload");
        // Session totals are monotonic within one telemetry instance. Either regression starts a new history.
        boolean reset=stopped||(nextDown!=null&&sessionDown!=null&&nextDown<sessionDown)
            ||(nextUp!=null&&sessionUp!=null&&nextUp<sessionUp);
        if(reset){samples.clear();lastAt=0;sessionDown=sessionUp=null;gap=true;}
        stopped=false;
        if(at<=lastAt)return; // Repeated rendering and out-of-order publications cannot manufacture samples.
        if(nextDown!=null)sessionDown=nextDown;
        if(nextUp!=null)sessionUp=nextUp;
        samples.add(new Sample(at,down,up,gap||lastAt>0&&at-lastAt>MAX_GAP_MS));
        lastAt=at;gap=false;
        trim(now);
    }
    synchronized List<Sample> read(long now){trim(now);ArrayList<Sample> visible=new ArrayList<>();for(Sample sample:samples)if(sample.at<=now)visible.add(sample);return Collections.unmodifiableList(visible);}
    synchronized String phase(){return phase;}
    static Long integer(JSONObject object,String key){
        if(object==null)return null;
        Object value=object.opt(key);
        if(!(value instanceof Integer)&&!(value instanceof Long))return null;
        long number=((Number)value).longValue();
        return number>=0&&number<=NetworkTelemetryState.MAX_COUNTER?number:null;
    }
    private void trim(long now){
        while(!samples.isEmpty()&&(samples.get(0).at<now-WINDOW_MS||samples.size()>MAX_SAMPLES))samples.remove(0);
    }
}
