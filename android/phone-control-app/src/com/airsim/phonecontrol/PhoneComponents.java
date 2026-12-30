package com.airsim.phonecontrol;

import android.content.Context;
import android.graphics.Color;
import android.graphics.Typeface;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.widget.ImageButton;
import android.widget.LinearLayout;
import android.widget.TextView;

import static com.airsim.phonecontrol.LocalPhoneUI.*;

/** Shared platform View components for the five Standalone destinations. */
final class PhoneComponents {
    private PhoneComponents() {}

    static LinearLayout.LayoutParams flex() {
        return new LinearLayout.LayoutParams(0, -2, 1);
    }

    static LinearLayout page(Context c, int inset) {
        LinearLayout body = column(c);
        body.setPaddingRelative(dp(c, inset), 0, dp(c, inset), dp(c, 16));
        return body;
    }

    static void medium(TextView view) {
        view.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
    }

    static void compact(TextView view) {
        view.setMaxLines(1);
        view.setEllipsize(TextUtils.TruncateAt.END);
    }

    static LinearLayout header(Context c, String name, Runnable back) {
        LinearLayout bar = row(c);
        bar.setMinimumHeight(dp(c, 64));
        if (back != null) {
            bar.addView(action(c, "back", "返回", back));
        } else if (name.equals("AirSIM")) {
            // Reuse the launcher foreground without a system mask, monochrome tint or text glyph.
            int id = c.getResources().getIdentifier("ic_launcher_foreground", "drawable", c.getPackageName());
            android.widget.ImageView logo = new android.widget.ImageView(c);
            logo.setImageDrawable(id == 0 ? c.getApplicationInfo().loadIcon(c.getPackageManager()) : c.getDrawable(id));
            logo.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(dp(c, 42), dp(c, 42));
            lp.setMarginStart(-dp(c, 9));
            lp.setMarginEnd(dp(c, 2));
            logo.setTranslationY(dp(c, 2));
            bar.addView(logo, lp);
        }
        TextView title = text(c, name, back == null ? 24 : 21, textColor(c));
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setAccessibilityHeading(true);
        bar.addView(title, flex());
        return bar;
    }

    static ImageButton action(Context c, String icon, String description, Runnable click) {
        ImageButton button = new ImageButton(c);
        button.setLayoutParams(new LinearLayout.LayoutParams(dp(c, 48), dp(c, 48)));
        button.setBackground(ripple(c, Color.TRANSPARENT, 24));
        button.setPadding(0, 0, 0, 0);
        button.setImageDrawable(icon(c, icon, muted(c), 24));
        button.setContentDescription(description);
        if (click != null) button.setOnClickListener(v -> click.run());
        return button;
    }

    static void divider(LinearLayout body) {
        Context c = body.getContext();
        View line = new View(c);
        line.setBackgroundColor(line(c));
        body.addView(line, -1, Math.max(1, dp(c, 1)));
    }

    static void section(LinearLayout body, String name) {
        Context c = body.getContext();
        TextView heading = text(c, name, 13, accent(c));
        medium(heading);
        heading.setAccessibilityHeading(true);
        heading.setPaddingRelative(dp(c, 2), dp(c, 17), 0, dp(c, 7));
        body.addView(heading);
    }

    /** A whole-row target. Values may wrap for long device names or large text. */
    static TextView entry(LinearLayout body, String symbol, String title, String value, Runnable click) {
        Context c = body.getContext();
        LinearLayout item = row(c);
        item.setMinimumHeight(dp(c, c.getResources().getConfiguration().screenHeightDp < 830 ? 50 : 53));
        item.setPaddingRelative(0, dp(c, 8), 0, dp(c, 8));
        item.setBackground(ripple(c, Color.TRANSPARENT, 12));
        item.setOnClickListener(v -> click.run());
        item.setFocusable(true);
        TextView label = text(c, title, 16, textColor(c));
        if (symbol != null) {
            label.setCompoundDrawablesRelative(icon(c, symbol, muted(c), 22), null, null, null);
            label.setCompoundDrawablePadding(dp(c, 13));
        }
        item.addView(label, flex());
        TextView detail = text(c, value, 14, muted(c));
        detail.setMaxWidth((int)(c.getResources().getDisplayMetrics().widthPixels * 0.44f));
        detail.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        detail.setCompoundDrawablesRelative(null, null, icon(c, "next", muted(c), 18), null);
        detail.setCompoundDrawablePadding(dp(c, 4));
        item.addView(detail);
        body.addView(item, -1, -2);
        return detail;
    }

    static LinearLayout pair(Context c, String left, String right, boolean rounded, Runnable first, Runnable second) {
        LinearLayout strip = row(c);
        int inset = dp(c, 3);
        strip.setPadding(inset, inset, inset, inset);
        strip.setBackground(shape(c, surface(c), rounded ? 28 : 13));
        for (int i = 0; i < 2; i++) {
            String label = i == 0 ? left : right;
            TextView item = button(c, label, false);
            item.setContentDescription(label);
            item.setPadding(dp(c, 3), dp(c, 6), dp(c, 3), dp(c, 6));
            item.setMinHeight(dp(c, 48));
            item.setTextSize(rounded ? 14 : 13);
            Runnable click = i == 0 ? first : second;
            item.setOnClickListener(v -> click.run());
            strip.addView(item, flex());
        }
        return strip;
    }

    static void select(LinearLayout strip, int selected, boolean rounded) {
        Context c = strip.getContext();
        for (int i = 0; i < strip.getChildCount(); i++) {
            TextView button = (TextView) strip.getChildAt(i);
            boolean on = i == selected;
            if (button.getTag() != null && button.isSelected() == on) continue;
            button.setTag(Boolean.TRUE);
            button.setSelected(on);
            button.setTextColor(on ? onContainer(c) : muted(c));
            button.setBackground(ripple(c, on ? container(c) : Color.TRANSPARENT, rounded ? 24 : 10));
            if (!rounded) {
                String label = button.getContentDescription().toString();
                if (on) {
                    android.text.SpannableString marked = new android.text.SpannableString("\uFFFC " + label);
                    marked.setSpan(new android.text.style.ImageSpan(icon(c, "check", onContainer(c), 16),
                            android.text.style.DynamicDrawableSpan.ALIGN_CENTER), 0, 1, 0);
                    button.setText(marked);
                } else button.setText(label);
            }
        }
    }
}
