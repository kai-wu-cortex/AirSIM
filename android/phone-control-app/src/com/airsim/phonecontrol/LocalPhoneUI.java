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
    private static int tone(Context c,int light,int night,int fallbackLight,int fallbackDark){return Build.VERSION.SDK_INT>=31?c.getColor(dark(c)?night:light):(dark(c)?fallbackDark:fallbackLight);}
    static int bg(Context c){return tone(c,android.R.color.system_neutral1_10,android.R.color.system_neutral1_900,0xfff8faf7,0xff121512);}
    static int surface(Context c){return tone(c,android.R.color.system_neutral1_50,android.R.color.system_neutral1_800,0xffeef1ec,0xff232822);}
    static int textColor(Context c){return tone(c,android.R.color.system_neutral1_900,android.R.color.system_neutral1_100,0xff191d19,0xffe1e5de);}
    static int muted(Context c){return tone(c,android.R.color.system_neutral2_700,android.R.color.system_neutral2_200,0xff424940,0xffbec9bc);}
    static int accent(Context c){return tone(c,android.R.color.system_accent1_600,android.R.color.system_accent1_200,0xff356a43,0xff9dd4a4);}
    static int onAccent(Context c){return tone(c,android.R.color.system_accent1_0,android.R.color.system_accent1_800,0xffffffff,0xff003916);}
    static int container(Context c){return tone(c,android.R.color.system_accent2_100,android.R.color.system_accent2_700,0xffd9e7d5,0xff394d39);}
    static int onContainer(Context c){return tone(c,android.R.color.system_accent2_900,android.R.color.system_accent2_100,0xff142616,0xffd9e7d5);}
    static int error(Context c){return dark(c)?0xffffb4ab:0xffba1a1a;}
    static int outline(Context c){return tone(c,android.R.color.system_neutral2_200,android.R.color.system_neutral2_700,0xffc1c9bd,0xff414a3f);}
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
                if(selected){paint.setColor(container(c));canvas.drawRoundRect(0,0,dp(c,64),dp(c,32),dp(c,16),dp(c,16),paint);}
                symbol.setBounds(dp(c,20),dp(c,4),dp(c,44),dp(c,28));symbol.draw(canvas);canvas.restoreToCount(save);}
            public void setAlpha(int a){symbol.setAlpha(a);}public void setColorFilter(android.graphics.ColorFilter f){symbol.setColorFilter(f);}
            public int getOpacity(){return android.graphics.PixelFormat.TRANSLUCENT;}
        };result.setBounds(0,0,dp(c,64),dp(c,32));return result;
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
