package dev.aayush.os;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.Switch;
import android.widget.TextView;

/**
 * Monochrome + McLaren #81 Papaya Design System for Aayush OS.
 */
public final class Theme {
    public static final int BG_OBSIDIAN      = 0xFF0A0A0A;
    public static final int BG_CARBON        = 0xFF141414;
    public static final int BG_ELEVATED      = 0xFF1C1C1C;
    public static final int BORDER_GRAPHITE  = 0xFF333333;
    public static final int PAPAYA           = 0xFFFF8000;
    public static final int PAPAYA_DIM       = 0x33FF8000;
    public static final int TEXT_PRIMARY     = 0xFFFFFFFF;
    public static final int TEXT_SECONDARY   = 0xFFB3B3B3;
    public static final int TEXT_MUTED       = 0xFF666666;
    public static final int TELEMETRY_GREEN  = 0xFF00E676;
    public static final int TELEMETRY_AMBER  = 0xFFFFC400;
    public static final int TELEMETRY_RED    = 0xFFFF5252;

    public static final Typeface MONO = Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL);
    public static final Typeface MONO_BOLD = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD);
    public static final Typeface SANS_BOLD = Typeface.create("sans-serif-medium", Typeface.BOLD);
    public static final Typeface SANS_MEDIUM = Typeface.create("sans-serif-medium", Typeface.NORMAL);
    public static final Typeface PILL_TYPO = Typeface.create("sans-serif-condensed-medium", Typeface.BOLD);

    public static int dp(Context ctx, float dp) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, ctx.getResources().getDisplayMetrics()));
    }

    public static GradientDrawable cardDrawable(Context ctx, int fillColor, int strokeColor, float radiusDp, float strokeDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fillColor);
        gd.setCornerRadius(dp(ctx, radiusDp));
        if (strokeDp > 0) {
            gd.setStroke(Math.max(1, dp(ctx, strokeDp)), strokeColor);
        }
        return gd;
    }

    public static LinearLayout createCard(Context ctx, boolean papayaHighlight) {
        LinearLayout card = new LinearLayout(ctx);
        card.setOrientation(LinearLayout.VERTICAL);
        int pad = dp(ctx, 16);
        card.setPadding(pad, pad, pad, pad);
        card.setBackground(cardDrawable(
                ctx,
                BG_CARBON,
                papayaHighlight ? PAPAYA : BORDER_GRAPHITE,
                16f,
                papayaHighlight ? 1.5f : 1f
        ));
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        lp.bottomMargin = dp(ctx, 12);
        card.setLayoutParams(lp);
        return card;
    }

    public static TextView createSectionLabel(Context ctx, String text) {
        TextView tv = new TextView(ctx);
        tv.setText(text.toUpperCase());
        tv.setTextColor(PAPAYA);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        tv.setTypeface(MONO_BOLD);
        tv.setLetterSpacing(0.12f);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
        );
        lp.bottomMargin = dp(ctx, 6);
        tv.setLayoutParams(lp);
        return tv;
    }

    public static TextView createPill(Context ctx, String label, int bgColor, int textColor, int borderColor) {
        TextView tv = new TextView(ctx);
        tv.setText(label);
        tv.setTextColor(textColor);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        tv.setTypeface(MONO_BOLD);
        tv.setGravity(Gravity.CENTER);
        int hPad = dp(ctx, 12);
        int vPad = dp(ctx, 7);
        tv.setPadding(hPad, vPad, hPad, vPad);
        tv.setBackground(cardDrawable(ctx, bgColor, borderColor, 999f, 1f));
        attachPressFeedback(tv);
        return tv;
    }

    /**
     * Attaches Apple-style tactile press scale animation + haptic feedback to any clickable view.
     */
    public static void attachPressFeedback(final View v) {
        v.setOnTouchListener((view, event) -> {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    view.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                    view.animate().scaleX(0.94f).scaleY(0.94f).alpha(0.85f).setDuration(85).start();
                    break;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    view.animate().scaleX(1.0f).scaleY(1.0f).alpha(1.0f).setDuration(130).start();
                    break;
            }
            return false;
        });
    }

    public interface ToggleListener {
        void onToggle(boolean isChecked);
    }

    /**
     * Creates an Apple-style toggle row with haptic feedback and Papaya/Green track styling.
     */
    public static LinearLayout createAppleToggleRow(Context ctx, String title, String subtitle,
                                                    boolean initial, ToggleListener listener) {
        LinearLayout row = new LinearLayout(ctx);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        int pad = dp(ctx, 10);
        row.setPadding(pad, pad, pad, pad);
        row.setBackground(cardDrawable(ctx, BG_ELEVATED, BORDER_GRAPHITE, 12f, 1f));

        LinearLayout textCol = new LinearLayout(ctx);
        textCol.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams tLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        tLp.rightMargin = dp(ctx, 10);
        textCol.setLayoutParams(tLp);

        TextView tvTitle = new TextView(ctx);
        tvTitle.setText(title);
        tvTitle.setTextColor(TEXT_PRIMARY);
        tvTitle.setTypeface(SANS_BOLD);
        tvTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        textCol.addView(tvTitle);

        if (subtitle != null && !subtitle.isEmpty()) {
            TextView tvSub = new TextView(ctx);
            tvSub.setText(subtitle);
            tvSub.setTextColor(TEXT_SECONDARY);
            tvSub.setTypeface(MONO);
            tvSub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10);
            textCol.addView(tvSub);
        }
        row.addView(textCol);

        Switch sw = new Switch(ctx);
        sw.setChecked(initial);
        int[][] states = new int[][]{new int[]{android.R.attr.state_checked}, new int[]{}};
        sw.setTrackTintList(new ColorStateList(states, new int[]{TELEMETRY_GREEN, BORDER_GRAPHITE}));
        sw.setThumbTintList(new ColorStateList(states, new int[]{TEXT_PRIMARY, TEXT_SECONDARY}));
        sw.setOnCheckedChangeListener((btn, checked) -> {
            btn.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
            if (listener != null) listener.onToggle(checked);
        });
        row.addView(sw);
        return row;
    }

    public static View createDivider(Context ctx) {
        View v = new View(ctx);
        v.setBackgroundColor(BORDER_GRAPHITE);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                Math.max(1, dp(ctx, 1))
        );
        lp.topMargin = dp(ctx, 10);
        lp.bottomMargin = dp(ctx, 10);
        v.setLayoutParams(lp);
        return v;
    }
}
