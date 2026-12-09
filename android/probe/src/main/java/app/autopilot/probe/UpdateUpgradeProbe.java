package app.autopilot.probe;

import android.app.Activity;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.view.accessibility.AccessibilityNodeInfo;
import org.json.JSONObject;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Locale;
import java.util.Set;
import javax.net.ssl.HttpsURLConnection;

/** Opt-in disposable-emulator probe of the unmodified production updater UI. */
public final class UpdateUpgradeProbe extends Instrumentation {
    private static final String PACKAGE="app.autopilot.android";
    private static final String FEED="https://github.com/gohrayson/autopilot-android/releases/latest/download/latest.json";
    private static final String CERT="6c6831265f4d5593b499b2bfc1bbcaf93f3eb4d143f49fef192d811d4b6060ab";
    private static final String CHECKS="Automatically check for updates";
    private static final String WIFI_DOWNLOADS="Automatically download on unmetered Wi-Fi";
    private static final String AUTO_INSTALL="Install automatically while VPN is stopped (Android 12+)";
    private static final Set<String> INSTALLERS=Set.of("com.android.packageinstaller","com.google.android.packageinstaller","com.android.permissioncontroller","com.google.android.permissioncontroller");
    private Bundle arguments;
    private UiAutomation ui;
    private String stage="arguments";
    @Override public void onCreate(Bundle value){arguments=value==null?new Bundle():value;start();}
    @Override public void onStart(){
        Bundle result=new Bundle();int code=Activity.RESULT_CANCELED;
        try{
            boolean emulator=Build.HARDWARE.contains("ranchu")||Build.HARDWARE.contains("goldfish")||Build.PRODUCT.startsWith("sdk_");
            require(emulator&&"true".equals(arguments.getString("disposable")),"DISPOSABLE_EMULATOR_REQUIRED");
            int oldCode=number("oldCode"),targetCode=number("targetCode");
            require(targetCode-oldCode>=2,"NONSEQUENTIAL_VERSION_GAP_REQUIRED");
            stage="old-package";PackageInfo old=officialPackage();require(version(old)==oldCode,"OLD_VERSION_NOT_INSTALLED");
            result.putInt("oldCode",oldCode);result.putInt("targetCode",targetCode);result.putString("certificateSha256",CERT);
            stage="canonical-manifest";JSONObject manifest=manifest();
            require(PACKAGE.equals(manifest.getString("packageName"))&&manifest.getInt("versionCode")==targetCode,"CANONICAL_TARGET_MISMATCH");
            String targetName=manifest.getString("versionName");result.putString("targetVersionName",targetName);
            ui=getUiAutomation();stage="old-app-launch";launch();stage="old-updates-menu";openUpdates();
            stage="disable-automatic-checks";setChecked(CHECKS,false);stage="disable-wifi-downloads";setChecked(WIFI_DOWNLOADS,false);stage="disable-automatic-installs";setChecked(AUTO_INSTALL,false);
            require(version(officialPackage())==oldCode,"APP_CHANGED_BEFORE_EXPLICIT_INSTALL");
            stage="verify-old-canonical-feed";verifyCanonicalFeed();
            // Normal Android installation permission is granted only inside the
            // explicitly disposable emulator, after unattended installs are off.
            stage="installation-permission";
            try(InputStream input=new ParcelFileDescriptor.AutoCloseInputStream(ui.executeShellCommand("appops set app.autopilot.android REQUEST_INSTALL_PACKAGES allow"))){
                String response=new String(read(input,4096),StandardCharsets.UTF_8);require(!response.contains("Error"),"INSTALL_PERMISSION_SETUP_FAILED");
            }
            stage="return-to-updates";launch();openUpdates();require(!checked(CHECKS)&&!checked(WIFI_DOWNLOADS)&&!checked(AUTO_INSTALL),"PREFERENCE_MARKERS_NOT_SAVED");
            stage="latest-check";tapText("Check now",15000);
            long deadline=SystemClock.elapsedRealtime()+240000;boolean requested=false,confirmed=false,ready=false,downloadClicked=false;
            while(SystemClock.elapsedRealtime()<deadline){
                PackageInfo current=officialPackage();
                if(version(current)==targetCode){require(requested&&confirmed&&targetName.equals(current.versionName),"UNOBSERVED_OR_WRONG_INSTALL");break;}
                require(version(current)==oldCode,"INTERMEDIATE_VERSION_INSTALLED");
                AccessibilityNodeInfo root=ui.getRootInActiveWindow();
                if(root!=null){
                    String owner=String.valueOf(root.getPackageName());
                    if(PACKAGE.equals(owner)){
                        AccessibilityNodeInfo install=find(root,"Install update",false);
                        if(!requested&&install!=null&&install.refresh()&&install.isEnabled()){
                            stage="observe-exact-target-ready";require(observeReadyText(targetName,deadline),"EXACT_TARGET_READY_TEXT_NOT_OBSERVED");
                            ready=true;stage="ready-install-click";tapText("Install update",Math.min(15000,Math.max(1,deadline-SystemClock.elapsedRealtime())));requested=true;stage="android-confirmation";
                        }else if(!requested&&!downloadClicked){
                            String action=find(root,"Resume download",false)!=null?"Resume download":"Download update";
                            stage="latest-download-click";if(tapEnabledOnce(action)){downloadClicked=true;result.putString("downloadAction",action);}stage="latest-download";
                        }
                    }else if(requested&&INSTALLERS.contains(owner)){
                        require(contains(root,"Autopilot"),"INSTALLER_APP_LABEL_MISMATCH");
                        AccessibilityNodeInfo accept=find(root,"Update",false);if(accept==null)accept=find(root,"Install",false);
                        if(accept!=null&&accept.isEnabled()){tapText(String.valueOf(accept.getText()),Math.min(5000,Math.max(1,deadline-SystemClock.elapsedRealtime())));confirmed=true;stage="replacement";}
                    }
                }
                SystemClock.sleep(250);
            }
            stage="updated-package";PackageInfo latest=officialPackage();require(version(latest)==targetCode&&targetName.equals(latest.versionName),"DIRECT_UPGRADE_NOT_COMPLETED");
            require(ready&&requested&&confirmed,"UPDATER_AND_INSTALLER_PROOF_INCOMPLETE");
            stage="preserved-preferences";launch();openUpdates();
            require(!checked(CHECKS)&&!checked(WIFI_DOWNLOADS)&&!checked(AUTO_INSTALL),"UPDATE_PREFERENCES_NOT_PRESERVED");verifyCanonicalFeed();
            result.putString("result","PASS");result.putBoolean("canonicalFeed",true);result.putBoolean("actualUpdaterUi",true);
            result.putBoolean("verifiedReadyObserved",true);result.putBoolean("androidConfirmationObserved",true);
            result.putBoolean("directVersionJump",true);result.putBoolean("preferencesPreserved",true);
            result.putBoolean("injectedTransport",false);result.putBoolean("identityBypass",false);code=Activity.RESULT_OK;
        }catch(Exception failure){result.putString("result","FAIL");result.putString("stage",stage);result.putString("errorType",failure.getClass().getSimpleName());result.putString("code",safeCode(failure.getMessage()));}
        finish(code,result);
    }
    private int number(String key)throws Exception{String value=arguments.getString(key,"");require(value.matches("[1-9][0-9]{0,9}"),"VERSION_ARGUMENT_INVALID");long parsed=Long.parseLong(value);require(parsed<=Integer.MAX_VALUE,"VERSION_ARGUMENT_INVALID");return(int)parsed;}
    @SuppressWarnings("deprecation") private PackageInfo officialPackage()throws Exception{
        int flags=Build.VERSION.SDK_INT>=28?PackageManager.GET_SIGNING_CERTIFICATES:PackageManager.GET_SIGNATURES;
        PackageInfo info=getTargetContext().getPackageManager().getPackageInfo(PACKAGE,flags);
        Signature[] signers=Build.VERSION.SDK_INT>=28?info.signingInfo==null?null:info.signingInfo.getApkContentsSigners():info.signatures;
        require(PACKAGE.equals(info.packageName)&&signers!=null&&signers.length==1,"PRODUCTION_PACKAGE_IDENTITY_REQUIRED");
        byte[] hash=MessageDigest.getInstance("SHA-256").digest(signers[0].toByteArray());StringBuilder hex=new StringBuilder();for(byte b:hash)hex.append(String.format(Locale.ROOT,"%02x",b&255));
        require(CERT.equals(hex.toString()),"PRODUCTION_CERTIFICATE_REQUIRED");return info;
    }
    @SuppressWarnings("deprecation") private static long version(PackageInfo info){return Build.VERSION.SDK_INT>=28?info.getLongVersionCode():info.versionCode;}
    private static JSONObject manifest()throws Exception{
        HttpsURLConnection connection=(HttpsURLConnection)new URL(FEED).openConnection();
        connection.setConnectTimeout(10000);connection.setReadTimeout(20000);connection.setInstanceFollowRedirects(true);
        try{require(connection.getResponseCode()==200,"CANONICAL_MANIFEST_HTTP_FAILED");try(InputStream input=connection.getInputStream()){return new JSONObject(new String(read(input,65536),StandardCharsets.UTF_8));}}
        finally{connection.disconnect();}
    }
    private static byte[] read(InputStream input,int maximum)throws IOException{
        ByteArrayOutputStream bytes=new ByteArrayOutputStream();byte[] buffer=new byte[4096];int count;while((count=input.read(buffer))!=-1){if(bytes.size()+count>maximum)throw new IOException("PROBE_BODY_BOUND");bytes.write(buffer,0,count);}return bytes.toByteArray();
    }
    private void launch()throws Exception{
        long until=SystemClock.elapsedRealtime()+15000,nextLaunch=0;
        while(SystemClock.elapsedRealtime()<until){
            AccessibilityNodeInfo root=ui.getRootInActiveWindow();if(root!=null&&PACKAGE.equals(String.valueOf(root.getPackageName())))return;
            if(SystemClock.elapsedRealtime()>=nextLaunch){
                Intent intent=getTargetContext().getPackageManager().getLaunchIntentForPackage(PACKAGE);require(intent!=null,"PRODUCTION_LAUNCH_INTENT_MISSING");
                try{getTargetContext().startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK|Intent.FLAG_ACTIVITY_CLEAR_TOP));}
                catch(SecurityException frozen){if(frozen.getMessage()==null||!frozen.getMessage().contains("currently frozen"))throw frozen;}
                // PackageManager exposes the new version before replacement's
                // temporary process-start freeze ends. Retry the fresh intent.
                nextLaunch=SystemClock.elapsedRealtime()+1000;
            }
            SystemClock.sleep(100);
        }
        throw new IOException("PRODUCTION_ACTIVITY_NOT_VISIBLE");
    }
    private void openUpdates()throws Exception{
        AccessibilityNodeInfo root=ui.getRootInActiveWindow();if(root!=null&&contains(root,"App updates")&&find(root,"Check now",false)!=null)return;
        String prefix=stage;stage=prefix+"-more-options";tapDescription("More options",15000);stage=prefix+"-updates-row";tapText("Updates",5000);stage=prefix+"-dialog";awaitText("App updates",5000);
    }
    private void verifyCanonicalFeed()throws Exception{
        tapText("Update server",10000);awaitText("Public HTTPS update feed",5000);
        AccessibilityNodeInfo edit=byClass(ui.getRootInActiveWindow(),"android.widget.EditText",0);
        require(edit!=null&&FEED.equals(String.valueOf(edit.getText())),"APP_FEED_IS_NOT_CANONICAL_LATEST");tapText("Cancel",5000);
    }
    private boolean checked(String text)throws Exception{return awaitCheckBox(text,5000).isChecked();}
    private AccessibilityNodeInfo awaitCheckBox(String text,long timeout)throws Exception{
        long until=SystemClock.elapsedRealtime()+timeout;
        while(SystemClock.elapsedRealtime()<until){AccessibilityNodeInfo node=find(ui.getRootInActiveWindow(),text,false);if(node!=null&&node.refresh()&&node.isCheckable()&&node.isEnabled())return node;SystemClock.sleep(100);}
        throw new IOException("PREFERENCE_CONTROL_UNAVAILABLE");
    }
    private void setChecked(String text,boolean expected)throws Exception{
        AccessibilityNodeInfo node=awaitCheckBox(text,10000);if(node.isChecked()==expected)return;
        node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.getId());awaitUiIdle();
        node=awaitCheckBox(text,10000);if(node.isChecked()==expected)return;
        require(node.performAction(AccessibilityNodeInfo.ACTION_CLICK),"UI_CLICK_REJECTED");
        // Observe the single click's asynchronous state update; never toggle again.
        long until=SystemClock.elapsedRealtime()+3000;
        while(SystemClock.elapsedRealtime()<until){node=find(ui.getRootInActiveWindow(),text,false);if(node!=null&&node.refresh()&&node.isCheckable()&&node.isEnabled()&&node.isChecked()==expected)return;SystemClock.sleep(100);}
        throw new IOException("PREFERENCE_NOT_APPLIED");
    }
    private boolean tapEnabledOnce(String text)throws Exception{
        AccessibilityNodeInfo node=find(ui.getRootInActiveWindow(),text,false);if(node==null||!node.refresh()||!node.isEnabled())return false;
        node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.getId());awaitUiIdle();
        node=find(ui.getRootInActiveWindow(),text,false);if(node==null||!node.refresh()||!node.isEnabled())return false;
        require(node.isClickable()&&node.performAction(AccessibilityNodeInfo.ACTION_CLICK),"UI_CLICK_REJECTED");return true;
    }
    private boolean observeReadyText(String versionName,long overallDeadline){
        String expected="Version "+versionName+" is ready to install";long until=Math.min(overallDeadline,SystemClock.elapsedRealtime()+10000);
        for(int scrolls=0;scrolls<=8&&SystemClock.elapsedRealtime()<until;scrolls++){
            awaitUiIdle();AccessibilityNodeInfo root=ui.getRootInActiveWindow();
            if(root==null||!PACKAGE.equals(String.valueOf(root.getPackageName())))return false;
            AccessibilityNodeInfo status=findReadySummary(root,expected,0);
            if(status!=null&&status.refresh()&&status.isVisibleToUser()&&exactReadyLine(status.getText(),expected))return true;
            AccessibilityNodeInfo scroll=byClass(root,"android.widget.ScrollView",0);
            if(scroll==null||!scroll.refresh()||!scroll.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD))return false;
        }
        return false;
    }
    private static boolean exactReadyLine(CharSequence value,String expected){
        if(value==null)return false;
        for(String line:value.toString().split("\\r?\\n",-1))if(expected.equals(line))return true;
        return false;
    }
    private static AccessibilityNodeInfo findReadySummary(AccessibilityNodeInfo node,String expected,int depth){
        if(node==null||depth>32)return null;
        if(node.isVisibleToUser()&&exactReadyLine(node.getText(),expected))return node;
        for(int i=0;i<node.getChildCount()&&i<256;i++){AccessibilityNodeInfo found=findReadySummary(node.getChild(i),expected,depth+1);if(found!=null)return found;}
        return null;
    }
    private void tapText(String text,long timeout)throws Exception{tapSelector(text,false,timeout);}
    private void tapDescription(String text,long timeout)throws Exception{tapSelector(text,true,timeout);}
    private void tapSelector(String text,boolean description,long timeout)throws Exception{
        long until=SystemClock.elapsedRealtime()+timeout;
        while(SystemClock.elapsedRealtime()<until){
            awaitUiIdle();AccessibilityNodeInfo node=find(ui.getRootInActiveWindow(),text,description);
            if(node!=null&&node.isEnabled()){
                node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SHOW_ON_SCREEN.getId());
                // Scrolling/layout/menu transitions invalidate accessibility nodes. Re-query
                // the same selector after idle instead of clicking an obsolete parent handle.
                awaitUiIdle();node=find(ui.getRootInActiveWindow(),text,description);
                for(int depth=0;node!=null&&depth<8;depth++,node=node.getParent()){
                    if(node.isClickable()&&node.isEnabled()){
                        if(node.performAction(AccessibilityNodeInfo.ACTION_CLICK)){awaitUiIdle();return;}
                        break;
                    }
                }
            }
            SystemClock.sleep(100);
        }
        throw new IOException(description?"APP_MENU_NOT_VISIBLE":"UI_CLICK_REJECTED");
    }
    private void awaitUiIdle(){try{ui.waitForIdle(150,1000);}catch(java.util.concurrent.TimeoutException changingUi){/* Retry selectors within their outer deadline. */}}
    private AccessibilityNodeInfo awaitText(String text,long timeout)throws Exception{
        long until=SystemClock.elapsedRealtime()+timeout;while(SystemClock.elapsedRealtime()<until){AccessibilityNodeInfo node=find(ui.getRootInActiveWindow(),text,false);if(node!=null&&node.isEnabled())return node;SystemClock.sleep(100);}throw new IOException("EXPECTED_UI_CONTROL_NOT_AVAILABLE");
    }
    private static AccessibilityNodeInfo find(AccessibilityNodeInfo root,String text,boolean description){return find(root,text,description,0);}
    private static AccessibilityNodeInfo find(AccessibilityNodeInfo node,String text,boolean description,int depth){
        if(node==null||depth>32)return null;CharSequence value=description?node.getContentDescription():node.getText();if(value!=null&&(description?text.contentEquals(value):text.equalsIgnoreCase(value.toString())))return node;
        for(int i=0;i<node.getChildCount()&&i<256;i++){AccessibilityNodeInfo found=find(node.getChild(i),text,description,depth+1);if(found!=null)return found;}return null;
    }
    private static AccessibilityNodeInfo byClass(AccessibilityNodeInfo node,String name,int depth){if(node==null||depth>32)return null;if(name.equals(String.valueOf(node.getClassName())))return node;for(int i=0;i<node.getChildCount()&&i<256;i++){AccessibilityNodeInfo found=byClass(node.getChild(i),name,depth+1);if(found!=null)return found;}return null;}
    private static boolean contains(AccessibilityNodeInfo node,String text){return contains(node,text,0);}
    private static boolean contains(AccessibilityNodeInfo node,String text,int depth){if(node==null||depth>32)return false;CharSequence value=node.getText();if(value!=null&&value.toString().contains(text))return true;for(int i=0;i<node.getChildCount()&&i<256;i++)if(contains(node.getChild(i),text,depth+1))return true;return false;}
    private static void require(boolean condition,String code)throws IOException{if(!condition)throw new IOException(code);}
    private static String safeCode(String value){return value!=null&&value.matches("[A-Z][A-Z0-9_]{1,80}")?value:"UPGRADE_PROBE_FAILED";}
}
