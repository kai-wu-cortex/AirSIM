package com.airsim.phonecontrol;

import android.app.Activity;
import android.content.Context;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.*;
import android.os.Build;
import android.view.*;
import android.widget.*;

/** Material color roles for the existing platform-View Standalone UI. */
final class LocalPhoneUI {
    static int dp(Context c,int v){return Math.round(v*c.getResources().getDisplayMetrics().density);}
    static boolean dark(Context c){return (c.getResources().getConfiguration().uiMode&Configuration.UI_MODE_NIGHT_MASK)==Configuration.UI_MODE_NIGHT_YES;}
    // AirSIM's fixed blue palette. System night mode still controls all paired roles.
    static int bg(Context c) { return dark(c) ? 0xff11141c : 0xfffaf9ff; }
    static int surface(Context c) { return dark(c) ? 0xff1c212e : 0xffeff2fb; }
    static int navigation(Context c) { return dark(c) ? 0xff1c202a : 0xffebeff9; }
    static int raised(Context c) { return dark(c) ? 0xff242b3b : Color.WHITE; }
    static int textColor(Context c) { return dark(c) ? 0xffe7ebfa : 0xff202531; }
    static int muted(Context c) { return dark(c) ? 0xffbac2d6 : 0xff535d6f; }
    static int accent(Context c) { return dark(c) ? 0xffaccbff : 0xff0b59c4; }
    static int onAccent(Context c) { return dark(c) ? 0xff002e69 : Color.WHITE; }
    static int container(Context c) { return dark(c) ? 0xff234677 : 0xffd3e4ff; }
    static int onContainer(Context c) { return dark(c) ? 0xffd4e6ff : 0xff123e7e; }
    static int success(Context c) { return dark(c) ? 0xff81dec4 : 0xff006b51; }
    static int error(Context c) { return dark(c) ? 0xffffb6a9 : 0xffa02a19; }
    static int errorSurface(Context c) { return dark(c) ? 0xff562920 : 0xffffe1d9; }
    static int warning(Context c) { return dark(c) ? 0xffffd28a : 0xff795900; }
    static int outline(Context c) { return dark(c) ? 0xff576278 : 0xffb9c3d6; }
    static int line(Context c) { return dark(c) ? 0x1ed2dcf5 : 0x21273e65; }
    static GradientDrawable shape(Context c,int color,int radius){GradientDrawable d=new GradientDrawable();d.setColor(color);d.setCornerRadius(dp(c,radius));return d;}
    static RippleDrawable ripple(Context c,int color,int radius){int ink=(textColor(c)&0x00ffffff)|0x18000000;return new RippleDrawable(ColorStateList.valueOf(ink),shape(c,color,radius),shape(c,Color.WHITE,radius));}
    static LinearLayout column(Context c){LinearLayout v=new LinearLayout(c);v.setOrientation(LinearLayout.VERTICAL);return v;}
    static LinearLayout row(Context c){LinearLayout v=new LinearLayout(c);v.setGravity(Gravity.CENTER_VERTICAL);return v;}
    static TextView text(Context c,String s,int size,int color){TextView t=new TextView(c);t.setText(s);t.setTextSize(size);t.setTextColor(color);t.setLineSpacing(dp(c,2),1);t.setFontFeatureSettings("kern");return t;}
    static TextView title(Context c,String s){TextView t=text(c,s,32,textColor(c));t.setTypeface(Typeface.create("sans-serif",Typeface.NORMAL));t.setAccessibilityHeading(true);return t;}
    static TextView button(Context c,String s,boolean primary){TextView t=new TextView(c){@Override public CharSequence getAccessibilityClassName(){return Button.class.getName();}};t.setText(s);t.setTextSize(14);t.setTextColor(primary?onAccent(c):onContainer(c));t.setGravity(Gravity.CENTER);t.setMinHeight(dp(c,48));t.setPadding(dp(c,18),dp(c,10),dp(c,18),dp(c,10));t.setTypeface(Typeface.create("sans-serif-medium",Typeface.NORMAL));t.setBackground(ripple(c,primary?accent(c):container(c),24));t.setFocusable(true);return t;}
    static Drawable icon(Context c,String name,int color,int size){int id=c.getResources().getIdentifier("local_"+name,"drawable",c.getPackageName());Drawable d=c.getDrawable(id==0?android.R.drawable.ic_menu_info_details:id).mutate();d.setTint(color);d.setBounds(0,0,dp(c,size),dp(c,size));return d;}
    static Drawable navigationIcon(Context c,String name,boolean selected){
        Drawable symbol=icon(c,name,selected?onContainer(c):muted(c),24);
        Drawable result=new Drawable(){
            final android.graphics.Paint paint=new android.graphics.Paint(3);
            public void draw(android.graphics.Canvas canvas){int save=canvas.save();canvas.translate(getBounds().left,getBounds().top);
                if(selected){paint.setColor(container(c));canvas.drawRoundRect(0,0,dp(c,58),dp(c,32),dp(c,16),dp(c,16),paint);}
                symbol.setBounds(dp(c,17),dp(c,4),dp(c,41),dp(c,28));symbol.draw(canvas);canvas.restoreToCount(save);}
            public void setAlpha(int a){symbol.setAlpha(a);}public void setColorFilter(android.graphics.ColorFilter f){symbol.setColorFilter(f);}
            public int getOpacity(){return android.graphics.PixelFormat.TRANSLUCENT;}
        };result.setBounds(0,0,dp(c,58),dp(c,32));return result;
    }
    static void leadingIcon(TextView v,String name,int color){v.setCompoundDrawablesRelative(icon(v.getContext(),name,color,22),null,null,null);v.setCompoundDrawablePadding(dp(v.getContext(),10));}
    static TextView iconButton(Context c,String name,String description,boolean primary){TextView t=button(c,"",primary);t.setPadding(dp(c,12),dp(c,12),dp(c,12),dp(c,12));t.setCompoundDrawables(icon(c,name,primary?onAccent(c):onContainer(c),24),null,null,null);t.setContentDescription(description);return t;}
    static ImageView avatar(Context c){ImageView v=new ImageView(c);v.setImageDrawable(icon(c,"person",onContainer(c),24));v.setPadding(dp(c,10),dp(c,10),dp(c,10),dp(c,10));v.setBackground(shape(c,container(c),22));v.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);return v;}
    static LinearLayout card(Context c){LinearLayout v=column(c);v.setPadding(dp(c,16),dp(c,16),dp(c,16),dp(c,16));v.setBackground(ripple(c,surface(c),24));return v;}
    static EditText input(Context c,String hint,int type){EditText t=new EditText(c);t.setTextColor(textColor(c));t.setHintTextColor(muted(c));t.setTextSize(16);t.setHint(hint);t.setInputType(type);t.setMinHeight(dp(c,56));t.setPadding(dp(c,20),dp(c,12),dp(c,20),dp(c,12));t.setBackground(shape(c,surface(c),28));return t;}
    static LinearLayout.LayoutParams top(Context c,int n){LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(-1,-2);p.topMargin=dp(c,n);return p;}
    static ScrollView scroll(Context c,View body){ScrollView s=new ScrollView(c);s.setFillViewport(true);s.setClipToPadding(false);s.addView(body);return s;}
    static void theme(Activity a){a.setTheme(dark(a)?android.R.style.Theme_Material_NoActionBar:android.R.style.Theme_Material_Light_NoActionBar);}
    static void window(Activity a){if(Build.VERSION.SDK_INT>=30)a.getWindow().setDecorFitsSystemWindows(false);a.getWindow().setStatusBarColor(Color.TRANSPARENT);a.getWindow().setNavigationBarColor(Color.TRANSPARENT);a.getWindow().setNavigationBarContrastEnforced(false);a.getWindow().getDecorView().setSystemUiVisibility(dark(a)?0:View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);}
    static void insets(Activity a,View root){window(a);final int l=root.getPaddingLeft(),t=root.getPaddingTop(),r=root.getPaddingRight(),b=root.getPaddingBottom();root.setOnApplyWindowInsetsListener((v,i)->{if(Build.VERSION.SDK_INT>=30){var bars=i.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());var ime=i.getInsets(WindowInsets.Type.ime());v.setPadding(l+bars.left,t+bars.top,r+bars.right,b+Math.max(bars.bottom,ime.bottom));return WindowInsets.CONSUMED;}v.setPadding(l+i.getSystemWindowInsetLeft(),t+i.getSystemWindowInsetTop(),r+i.getSystemWindowInsetRight(),b+i.getSystemWindowInsetBottom());return i.consumeSystemWindowInsets();});}
}
