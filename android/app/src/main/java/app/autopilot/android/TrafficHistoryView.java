package app.autopilot.android;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Typeface;
import android.view.View;
import java.text.DateFormat;
import java.util.Date;
import java.util.List;
import java.util.Locale;

/** Native, accessible two-minute graph. Empty intervals remain empty, including stopped sampling. */
final class TrafficHistoryView extends View {
    static final int DOWNLOAD=0xff51e1e8,UPLOAD=0xffb7a2ff;
    private final Paint paint=new Paint(Paint.ANTI_ALIAS_FLAG);
    private final TrafficHistory history;
    private final float density;
    TrafficHistoryView(Context context,TrafficHistory history){
        super(context);this.history=history;density=getResources().getDisplayMetrics().density;
        setMinimumHeight(dp(184));setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
    }
    void refresh(){
        long now=System.currentTimeMillis();List<TrafficHistory.Sample> samples=history.read(now);
        Long peak=peak(samples);String state=sampleState(samples,now);
        setContentDescription("Traffic history, last two minutes. Download is cyan; upload is violet and dashed. "+
            (peak==null?"No measured history yet.":"Window peak "+rate(peak)+". ")+state+". Gaps mean no measurement.");
        invalidate();
    }
    @Override protected void onMeasure(int widthSpec,int heightSpec){
        setMeasuredDimension(resolveSize(dp(320),widthSpec),resolveSize(dp(184),heightSpec));
    }
    @Override protected void onDraw(Canvas canvas){
        super.onDraw(canvas);long now=System.currentTimeMillis();List<TrafficHistory.Sample> samples=history.read(now);
        Long peak=peak(samples);float left=dp(4),right=getWidth()-dp(4),top=dp(37),bottom=getHeight()-dp(45);
        paint.setTypeface(Typeface.MONOSPACE);paint.setTextSize(dp(10));paint.setStyle(Paint.Style.FILL);paint.setColor(0xff9bb0c9);
        canvas.drawText(peak==null?"NO MEASURED HISTORY YET":peak==0?"MEASURED IDLE TRAFFIC":"WINDOW PEAK "+rate(peak),left,dp(13),paint);
        paint.setColor(DOWNLOAD);canvas.drawText("↓ DOWNLOAD",left,dp(30),paint);
        paint.setColor(UPLOAD);canvas.drawText("↑ UPLOAD - -",Math.max(dp(112),right-dp(104)),dp(30),paint);
        paint.setColor(0xff20364c);paint.setStrokeWidth(dp(1));
        for(int i=0;i<=3;i++){float y=top+(bottom-top)*i/3;canvas.drawLine(left,y,right,y,paint);}
        for(int i=0;i<=4;i++){float x=left+(right-left)*i/4;canvas.drawLine(x,top,x,bottom,paint);}
        drawSeries(canvas,samples,false,now,left,right,top,bottom,Math.max(peak==null?0:peak,1));
        drawSeries(canvas,samples,true,now,left,right,top,bottom,Math.max(peak==null?0:peak,1));
        paint.setStyle(Paint.Style.FILL);paint.setPathEffect(null);paint.setColor(0xff9bb0c9);paint.setTextSize(dp(10));
        canvas.drawText("−2 MIN",left,bottom+dp(17),paint);
        String end="NOW";canvas.drawText(end,right-paint.measureText(end),bottom+dp(17),paint);
        paint.setTextSize(dp(10));canvas.drawText(sampleState(samples,now),left,getHeight()-dp(6),paint);
    }
    private void drawSeries(Canvas canvas,List<TrafficHistory.Sample> samples,boolean upload,long now,float left,float right,float top,float bottom,long scale){
        paint.setColor(upload?UPLOAD:DOWNLOAD);paint.setStyle(Paint.Style.STROKE);paint.setStrokeWidth(dp(2));
        paint.setPathEffect(upload?new android.graphics.DashPathEffect(new float[]{dp(5),dp(4)},0):null);
        Path path=new Path();Long prior=null;
        for(TrafficHistory.Sample sample:samples){
            Long value=upload?sample.up:sample.down;
            if(value==null||sample.at>now){prior=null;continue;}
            float x=left+(float)(sample.at-now+TrafficHistory.WINDOW_MS)/TrafficHistory.WINDOW_MS*(right-left);
            float y=bottom-(float)((double)value/scale)*(bottom-top);
            if(prior==null||sample.breakBefore||sample.at-prior>TrafficHistory.MAX_GAP_MS)path.moveTo(x,y);else path.lineTo(x,y);
            prior=sample.at;
        }
        canvas.drawPath(path,paint);
        // A single genuine observation still has a visible marker; it is never extended to "now".
        paint.setPathEffect(null);paint.setStyle(Paint.Style.FILL);
        for(TrafficHistory.Sample sample:samples){Long value=upload?sample.up:sample.down;if(value==null||sample.at>now)continue;
            float x=left+(float)(sample.at-now+TrafficHistory.WINDOW_MS)/TrafficHistory.WINDOW_MS*(right-left);
            float y=bottom-(float)((double)value/scale)*(bottom-top);canvas.drawCircle(x,y,dp(upload?1.5f:2),paint);}
    }
    private static Long peak(List<TrafficHistory.Sample> samples){Long peak=null;for(TrafficHistory.Sample s:samples){if(s.down!=null)peak=peak==null?s.down:Math.max(peak,s.down);if(s.up!=null)peak=peak==null?s.up:Math.max(peak,s.up);}return peak;}
    private String sampleState(List<TrafficHistory.Sample> samples,long now){
        if("idle".equals(history.phase()))return "Sampling stopped";
        if(!"available".equals(history.phase()))return "Sampling unavailable";
        long at=0;for(TrafficHistory.Sample s:samples)if(s.down!=null||s.up!=null)at=s.at;
        if(at==0)return "Waiting for a measured rate";
        return now-at>TrafficHistory.MAX_GAP_MS?"Sample stale · gaps are unmeasured":"Sample "+DateFormat.getTimeInstance(DateFormat.MEDIUM).format(new Date(at));
    }
    private static String rate(long value){String[] units={"B/s","KiB/s","MiB/s","GiB/s","TiB/s","PiB/s"};double n=value;int i=0;while(n>=1024&&i<units.length-1){n/=1024;i++;}return String.format(Locale.ROOT,i==0?"%.0f %s":"%.1f %s",n,units[i]);}
    private int dp(float value){return Math.round(value*density);}
}
