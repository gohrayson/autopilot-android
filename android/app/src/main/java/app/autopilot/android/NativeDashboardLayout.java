package app.autopilot.android;

import android.content.Context;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.util.EnumMap;

/** The six destinations share the desktop organization; every pane remains a native Android view. */
final class NativeDashboardLayout extends LinearLayout {
    enum Destination {
        CONNECTION("Connection",R.id.nav_connection,R.id.view_connection),NODES("Nodes",R.id.nav_nodes,R.id.view_nodes),
        ROUTING("Routing",R.id.nav_routing,R.id.view_routing),PROTECTION("Protection",R.id.nav_protection,R.id.view_protection),
        ACCOUNTS("Accounts",R.id.nav_accounts,R.id.view_accounts),SETTINGS("Settings",R.id.nav_settings,R.id.view_settings);
        final String label;final int navId,paneId;
        Destination(String label,int navId,int paneId){this.label=label;this.navId=navId;this.paneId=paneId;}
    }
    private static final int BG=0xff07101b,INK=0xfff0f6ff,MUTED=0xff9bb0c9,CYAN=0xff51e1e8;
    private final EnumMap<Destination,LinearLayout> panes=new EnumMap<>(Destination.class);
    private final EnumMap<Destination,Button> buttons=new EnumMap<>(Destination.class);
    private final TextView title,kicker,routeStatus;
    private final ScrollView scroll;
    private final Button menu;
    private final android.content.SharedPreferences display;
    private Destination destination=Destination.CONNECTION;
    NativeDashboardLayout(Context context){
        super(context);display=context.getSharedPreferences("dashboard-display",Context.MODE_PRIVATE);setOrientation(VERTICAL);setBackgroundColor(BG);
        LinearLayout header=new LinearLayout(context);header.setGravity(Gravity.CENTER_VERTICAL);header.setPadding(dp(18),dp(12),dp(14),dp(10));
        LinearLayout brand=column();TextView name=label("AUTOPILOT",22,INK);name.setTypeface(Typeface.MONOSPACE,Typeface.BOLD);name.setLetterSpacing(.10f);brand.addView(name);
        TextView build=label("ANDROID / v"+BuildConfig.VERSION_NAME,10,MUTED);build.setTypeface(Typeface.MONOSPACE);brand.addView(build);
        header.addView(brand,new LayoutParams(0,-2,1));
        menu=new Button(context);menu.setText("•••");menu.setAllCaps(false);menu.setTextColor(CYAN);menu.setBackgroundTintList(null);menu.setBackgroundColor(BG);menu.setContentDescription("More options");menu.setMinWidth(dp(48));menu.setMinimumHeight(dp(48));header.addView(menu,new LayoutParams(dp(52),dp(48)));addView(header);
        View rule=new View(context);rule.setBackgroundColor(0xff21364d);addView(rule,new LayoutParams(-1,dp(1)));
        boolean rail=getResources().getConfiguration().screenWidthDp>=720;
        LinearLayout workspace=new LinearLayout(context);workspace.setOrientation(rail?HORIZONTAL:VERTICAL);addView(workspace,new LayoutParams(-1,0,1));
        LinearLayout navigation=column();navigation.setPadding(dp(10),dp(8),dp(10),dp(8));navigation.setBackgroundColor(0xff0a1725);
        if(rail){workspace.addView(navigation,new LayoutParams(dp(178),-1));for(Destination d:Destination.values())navigation.addView(nav(d),new LayoutParams(-1,-2));}
        else{
            workspace.addView(navigation,new LayoutParams(-1,-2));
            for(int r=0;r<2;r++){LinearLayout line=new LinearLayout(context);navigation.addView(line,new LayoutParams(-1,-2));for(int c=0;c<3;c++)line.addView(nav(Destination.values()[r*3+c]),new LayoutParams(0,-2,1));}
        }
        scroll=new ScrollView(context);scroll.setFillViewport(true);scroll.setClipToPadding(false);
        if(rail)workspace.addView(scroll,new LayoutParams(0,-1,1));else workspace.addView(scroll,new LayoutParams(-1,0,1));
        LinearLayout body=column();body.setPadding(dp(18),dp(18),dp(18),dp(28));scroll.addView(body,new ScrollView.LayoutParams(-1,-2));
        kicker=label("CONNECTION / LIVE CONTROL",10,CYAN);kicker.setTypeface(Typeface.MONOSPACE);kicker.setLetterSpacing(.06f);body.addView(kicker);
        title=label("Connection",27,INK);title.setId(R.id.dashboard_title);title.setTypeface(null,Typeface.BOLD);if(android.os.Build.VERSION.SDK_INT>=28)title.setAccessibilityHeading(true);body.addView(title);
        routeStatus=label("No active route",12,MUTED);routeStatus.setPadding(0,dp(6),0,dp(2));routeStatus.setId(R.id.dashboard_route_status);body.addView(routeStatus);
        for(Destination d:Destination.values()){LinearLayout pane=column();pane.setId(d.paneId);panes.put(d,pane);body.addView(pane,new LayoutParams(-1,-2));}
        Destination saved=Destination.CONNECTION;
        try{saved=Destination.valueOf(display.getString("destination","CONNECTION"));}catch(IllegalArgumentException ignored){}
        choose(saved,false);
    }
    LinearLayout pane(Destination destination){return panes.get(destination);}
    Button menuAnchor(){return menu;}
    Destination destination(){return destination;}
    void status(String value){routeStatus.setText(value);}
    void choose(Destination next,boolean announce){
        destination=next;
        display.edit().putString("destination",next.name()).apply();
        for(Destination d:Destination.values()){
            boolean active=d==next;panes.get(d).setVisibility(active?VISIBLE:GONE);Button button=buttons.get(d);button.setSelected(active);
            button.setTextColor(active?CYAN:MUTED);GradientDrawable background=new GradientDrawable();background.setColor(active?0xff17364a:0xff0a1725);background.setCornerRadius(dp(8));if(active)background.setStroke(dp(1),0xff316575);button.setBackground(background);
            button.setContentDescription(d.label+(active?", current destination":""));
        }
        title.setText(next.label);kicker.setText(next.name()+" / "+(next==Destination.CONNECTION?"LIVE CONTROL":"CONTROL SYSTEM"));scroll.scrollTo(0,0);
        if(announce)title.announceForAccessibility(next.label);
    }
    private Button nav(Destination destination){
        Button button=new Button(getContext());button.setId(destination.navId);button.setText(destination.label);button.setAllCaps(false);button.setTextSize(13);button.setMinWidth(0);button.setMinimumWidth(0);button.setMinHeight(dp(48));button.setMinimumHeight(dp(48));button.setBackgroundTintList(null);button.setPadding(dp(5),dp(4),dp(5),dp(4));button.setOnClickListener(v->choose(destination,true));buttons.put(destination,button);return button;
    }
    private LinearLayout column(){LinearLayout view=new LinearLayout(getContext());view.setOrientation(VERTICAL);return view;}
    private TextView label(String value,int size,int color){TextView view=new TextView(getContext());view.setText(value);view.setTextSize(size);view.setTextColor(color);return view;}
    private int dp(float value){return Math.round(value*getResources().getDisplayMetrics().density);}
}
