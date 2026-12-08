package app.autopilot.android;

import org.json.JSONObject;
import org.junit.Test;
import java.util.List;
import static org.junit.Assert.*;

/** Display-model contract against the exact Android telemetry JSON schema. */
public final class TrafficHistoryTest {
    private static JSONObject sample(long at,Object down,Object up,long sessionDown,long sessionUp)throws Exception{
        return new JSONObject().put("phase","available").put("checkedAt",at)
            .put("downloadRate",down==null?JSONObject.NULL:down).put("uploadRate",up==null?JSONObject.NULL:up)
            .put("sessionDownload",sessionDown).put("sessionUpload",sessionUp);
    }
    @Test public void firstUnknownAndMeasuredIdleStayDifferent()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,null,null,0,0),1000);h.push(sample(3000,0,0,0,0),3000);
        List<TrafficHistory.Sample> points=h.read(3000);assertNull(points.get(0).down);assertNull(points.get(0).up);
        assertEquals(Long.valueOf(0),points.get(1).down);assertEquals(Long.valueOf(0),points.get(1).up);
    }
    @Test public void snapshotsDoNotDuplicateOrReorderOrResetOnOldCounters()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,50,5),1000);h.push(sample(3000,200,20,100,10),3000);
        h.push(sample(3000,999,999,0,0),3000);h.push(sample(2000,999,999,0,0),3000);
        List<TrafficHistory.Sample> points=h.read(3000);assertEquals(2,points.size());assertEquals(1000,points.get(0).at);assertEquals(Long.valueOf(200),points.get(1).down);
    }
    @Test public void missingAndUnavailableSnapshotsBreakLinesWithoutInventingZero()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,10,1),1000);
        h.push(new JSONObject().put("phase","unavailable").put("checkedAt",1000),2000);
        assertEquals(1,h.read(2000).size());h.push(sample(3000,200,20,20,2),3000);assertTrue(h.read(3000).get(1).breakBefore);
        h.push(null,3500);h.push(sample(4000,300,30,30,3),4000);assertTrue(h.read(4000).get(2).breakBefore);
        h.push(sample(5000,null,40,40,4),5000);assertNull(h.read(5000).get(3).down);assertEquals(Long.valueOf(40),h.read(5000).get(3).up);
    }
    @Test public void invalidValuesStayUnknownInTheirOwnDirection()throws Exception{
        TrafficHistory h=new TrafficHistory();long at=1000;
        for(Object invalid:new Object[]{-1,1.5,"22",NetworkTelemetryState.MAX_COUNTER+1,JSONObject.NULL}){
            h.push(sample(at,invalid,7,at,at),at);TrafficHistory.Sample s=h.read(at).get(h.read(at).size()-1);
            assertNull(s.down);assertEquals(Long.valueOf(7),s.up);at+=1000;
        }
    }
    @Test public void invalidMissingFutureAndStaleTimestampsAreNotSamples()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,10,1),1000);
        for(Object invalid:new Object[]{0,-1,1.5,"2000",JSONObject.NULL,1_000_000L}){
            h.push(sample(2000,200,20,20,2).put("checkedAt",invalid),2000);
        }
        h.push(new JSONObject().put("phase","available").put("downloadRate",200),2000);
        assertEquals(1,h.read(2000).size());h.push(sample(3000,200,20,20,2),3000);assertTrue(h.read(3000).get(1).breakBefore);
        h.push(sample(1,999,999,999,999),TrafficHistory.WINDOW_MS+2);assertEquals(0,h.read(TrafficHistory.WINDOW_MS+3001).size());
    }
    @Test public void eitherSessionCounterRegressionClearsOldHistory()throws Exception{
        for(boolean upload:new boolean[]{false,true}){
            TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,100,100),1000);h.push(sample(3000,200,20,upload?110:0,upload?0:110),3000);
            assertEquals(1,h.read(3000).size());assertEquals(3000,h.read(3000).get(0).at);assertTrue(h.read(3000).get(0).breakBefore);
        }
    }
    @Test public void stoppedSamplingDoesNotAppendZerosAndNextSessionStartsFresh()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,0,0),1000);h.push(new JSONObject().put("phase","idle"),2000);
        assertEquals("idle",h.phase());assertEquals(1,h.read(2000).size());h.push(sample(3000,null,null,0,0),3000);
        assertEquals(1,h.read(3000).size());assertEquals(3000,h.read(3000).get(0).at);assertNull(h.read(3000).get(0).down);
    }
    @Test public void elapsedGapsAreExplicitAndMemoryHasTimeAndCountBounds()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,100,10,1,1),1000);h.push(sample(12000,200,20,2,2),12000);
        assertTrue(h.read(12000).get(1).breakBefore);
        for(int i=0;i<500;i++)h.push(sample(13000+i,200,20,3+i,3+i),13000+i);
        assertEquals(TrafficHistory.MAX_SAMPLES,h.read(13500).size());
        assertTrue(h.read(13500+TrafficHistory.WINDOW_MS).isEmpty());
    }
    @Test public void readsCannotMutateStoredSamples()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(1000,1,2,1,2),1000);
        try{h.read(1000).clear();fail("History must be immutable");}catch(UnsupportedOperationException expected){}
        assertEquals(1,h.read(1000).size());
    }
    @Test public void clockRollbackCannotDisplayFutureObservations()throws Exception{
        TrafficHistory h=new TrafficHistory();h.push(sample(3000,100,10,1,1),3000);
        assertTrue(h.read(2000).isEmpty());assertEquals(1,h.read(3000).size());
    }
}
