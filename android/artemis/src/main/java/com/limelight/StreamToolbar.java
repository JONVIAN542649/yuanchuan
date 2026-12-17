package com.limelight;

import android.annotation.SuppressLint;
import android.app.AlertDialog;
import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.widget.CheckBox;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.function.Supplier;

/** In-window controls. Only the toolbar receives touches, leaving the desktop interactive. */
final class StreamToolbar extends LinearLayout {
    static final class Action {
        final String id;
        final String label;
        final String help;
        final Runnable run;

        Action(String id, String label, String help, Runnable run) {
            this.id = id;
            this.label = label;
            this.help = help;
            this.run = run;
        }
    }

    private enum Page { COMMON, ALL, EDIT, CLOSED }
    private static final int ACCENT = 0xff9be5ff;
    private static final int PANEL = 0xed19212e;
    private static final int ROW = 44;
    private static final String PINNED = "pinned";
    private final Game game;
    private final FrameLayout parent;
    private final SharedPreferences settings;
    private final Supplier<List<Action>> actions;
    private final Set<String> pinned;
    private final ScrollView scroll;
    private final LinearLayout rows;
    private final TextView handle;
    private final LinearLayout footer;
    private Page page = Page.COMMON;
    private float xRatio = 0, yRatio = 0.5f;
    private float startX, startY, originalX, originalY;
    private boolean moving;
    private int safeLeft, safeTop, safeRight, safeBottom;

    StreamToolbar(Game game, FrameLayout parent, Supplier<List<Action>> actions) {
        super(game);
        this.game = game;
        this.parent = parent;
        this.actions = actions;
        settings = game.getSharedPreferences("yuan_stream_toolbar", Context.MODE_PRIVATE);
        pinned = new HashSet<>(settings.getStringSet(PINNED,
                new HashSet<>(Arrays.asList("ime", "zoom", "rotate", "keyboard"))));
        setOrientation(VERTICAL);
        setBackground(shape(PANEL, 16));
        setElevation(dp(12));
        setClickable(true);
        handle = text("", 15, ACCENT);
        handle.setTypeface(Typeface.DEFAULT_BOLD);
        handle.setOnClickListener(v -> show(page == Page.CLOSED ? Page.COMMON : Page.CLOSED));
        handle.setOnTouchListener(this::drag);
        addView(handle, new LayoutParams(LayoutParams.MATCH_PARENT, dp(ROW)));
        rows = new LinearLayout(game);
        rows.setOrientation(VERTICAL);
        scroll = new ScrollView(game);
        scroll.addView(rows);
        addView(scroll, new LayoutParams(LayoutParams.MATCH_PARENT, 0));
        footer = new LinearLayout(game);
        footer.setGravity(Gravity.CENTER);
        addView(footer, new LayoutParams(LayoutParams.MATCH_PARENT, dp(ROW)));
        setOnApplyWindowInsetsListener((v, insets) -> {
            if (android.os.Build.VERSION.SDK_INT >= 28) {
                android.view.DisplayCutout cutout = insets.getDisplayCutout();
                safeLeft = cutout == null ? 0 : cutout.getSafeInsetLeft();
                safeRight = cutout == null ? 0 : cutout.getSafeInsetRight();
                safeTop = cutout == null ? 0 : cutout.getSafeInsetTop();
                safeBottom = cutout == null ? 0 : cutout.getSafeInsetBottom();
                resize();
            }
            return insets;
        });
        parent.addView(this, new FrameLayout.LayoutParams(dp(154), LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.LEFT));
        parent.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (r - l != or - ol || b - t != ob - ot) resize();
        });
        show(Page.COMMON);
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private GradientDrawable shape(int color, int radius) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radius));
        return drawable;
    }

    private TextView text(String value, int size, int color) {
        TextView label = new TextView(game);
        label.setGravity(Gravity.CENTER);
        label.setText(value);
        label.setTextSize(size);
        label.setTextColor(color);
        label.setSingleLine(true);
        label.setBackgroundResource(android.R.drawable.list_selector_background);
        return label;
    }

    private void addFooter(String label, Page next) {
        TextView button = text(label, 14, ACCENT);
        button.setOnClickListener(v -> show(next));
        footer.addView(button, new LayoutParams(0, LayoutParams.MATCH_PARENT, 1));
    }

    void toggleAll() {
        show(page == Page.ALL || page == Page.EDIT ? Page.COMMON : Page.ALL);
    }

    private void show(Page next) {
        page = next;
        rows.removeAllViews();
        footer.removeAllViews();
        boolean closed = page == Page.CLOSED;
        scroll.setVisibility(closed ? GONE : VISIBLE);
        footer.setVisibility(closed ? GONE : VISIBLE);
        handle.setText(closed ? "☰" : page == Page.EDIT ? "⠿  选择常用项  ‹" :
                page == Page.ALL ? "⠿  全部功能  ‹" : "⠿  常用  ‹");
        handle.setContentDescription(closed ? "展开远控菜单，可拖动" : "收起远控菜单，可拖动");
        if (!closed) {
            for (Action action : actions.get()) {
                if (page != Page.COMMON || pinned.contains(action.id) ||
                        (action.id.equals("zoom") && game.isZoomModeEnabled())) {
                    addAction(action);
                }
            }
            if (page == Page.EDIT) {
                addFooter("完成", Page.COMMON);
            } else {
                if (page == Page.COMMON) addFooter("全部", Page.ALL);
                else addFooter("常用", Page.COMMON);
                addFooter("自定义", Page.EDIT);
            }
        }
        resize();
        scroll.scrollTo(0, 0);
    }

    private void addAction(Action action) {
        LinearLayout row = new LinearLayout(game);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(4), 0, dp(4), 0);
        TextView button;
        if (page == Page.EDIT) {
            CheckBox check = new CheckBox(game);
            check.setText(action.label);
            check.setTextSize(13);
            check.setTextColor(Color.WHITE);
            check.setButtonTintList(android.content.res.ColorStateList.valueOf(ACCENT));
            check.setChecked(pinned.contains(action.id));
            check.setOnCheckedChangeListener((view, checked) -> {
                if (checked) pinned.add(action.id);
                else pinned.remove(action.id);
                settings.edit().putStringSet(PINNED, new HashSet<>(pinned)).apply();
            });
            button = check;
        } else {
            button = text(action.label, 14, Color.WHITE);
            button.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
            button.setPadding(dp(12), 0, 0, 0);
            if (action.id.equals("zoom") && game.isZoomModeEnabled()) button.setTextColor(ACCENT);
            button.setOnClickListener(v -> {
                action.run.run();
                if (action.id.equals("zoom")) show(Page.COMMON);
            });
            if (action.id.equals("ime")) {
                button.setOnLongClickListener(v -> {
                    game.toggleFullKeyboard();
                    return true;
                });
            }
        }
        row.addView(button, new LayoutParams(0, LayoutParams.MATCH_PARENT, 1));
        if (action.help != null) {
            TextView help = text("?", 13, ACCENT);
            GradientDrawable circle = shape(Color.TRANSPARENT, 11);
            circle.setStroke(dp(1), ACCENT);
            help.setBackground(circle);
            FrameLayout hitArea = new FrameLayout(game);
            hitArea.addView(help, new FrameLayout.LayoutParams(dp(20), dp(20), Gravity.CENTER));
            hitArea.setContentDescription(action.label + "说明");
            hitArea.setOnClickListener(v -> new AlertDialog.Builder(game)
                    .setTitle(action.label).setMessage(action.help)
                    .setPositiveButton(android.R.string.ok, null).show());
            row.addView(hitArea, new LayoutParams(dp(40), LayoutParams.MATCH_PARENT));
        }
        rows.addView(row, new LayoutParams(LayoutParams.MATCH_PARENT, dp(ROW)));
    }

    private void resize() {
        int height = Math.max(0, parent.getHeight() - safeTop - safeBottom - dp(16 + ROW * 2));
        int listHeight = Math.min(height, rows.getChildCount() * dp(ROW));
        if (scroll.getLayoutParams().height != listHeight) {
            scroll.getLayoutParams().height = listHeight;
            scroll.requestLayout();
        }
        int width = dp(page == Page.CLOSED ? 46 : page == Page.EDIT ? 194 : 154);
        if (getLayoutParams().width != width) {
            getLayoutParams().width = width;
            requestLayout();
        }
        position();
    }

    private int travelX() {
        return Math.max(0, parent.getWidth() - safeLeft - safeRight - getLayoutParams().width - dp(16));
    }

    private int travelY() {
        int height = dp(ROW) + (page == Page.CLOSED ? 0 : dp(ROW) + scroll.getLayoutParams().height);
        return Math.max(0, parent.getHeight() - safeTop - safeBottom - height - dp(16));
    }

    private void position() {
        setTranslationX(safeLeft + dp(8) + xRatio * travelX());
        setTranslationY(safeTop + dp(8) + yRatio * travelY());
    }

    @SuppressLint("ClickableViewAccessibility")
    private boolean drag(View view, MotionEvent event) {
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                startX = event.getRawX();
                startY = event.getRawY();
                originalX = getTranslationX();
                originalY = getTranslationY();
                moving = false;
                return true;
            case MotionEvent.ACTION_MOVE:
                float dx = event.getRawX() - startX;
                float dy = event.getRawY() - startY;
                if (!moving && Math.hypot(dx, dy) < ViewConfiguration.get(game).getScaledTouchSlop()) return true;
                moving = true;
                if (travelX() > 0) xRatio = Math.min(1, Math.max(0, (originalX + dx - safeLeft - dp(8)) / travelX()));
                if (travelY() > 0) yRatio = Math.min(1, Math.max(0, (originalY + dy - safeTop - dp(8)) / travelY()));
                position();
                return true;
            case MotionEvent.ACTION_UP:
                if (!moving) view.performClick();
                return true;
            default:
                return true;
        }
    }
}
