package com.limelight;

import android.annotation.SuppressLint;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import static com.limelight.binding.input.KeyboardTranslator.*;

/** A movable, non-focusable keyboard. Windows handles layout and IME composition. */
final class FloatingKeyboard extends LinearLayout {
    private final Game game;
    private final FrameLayout parent;
    private boolean shift, large;
    private float x = .5f, y = .9f, dx, dy;
    private final Runnable repeatDelete = new Runnable() {
        @Override public void run() {
            if (!isShown()) return;
            send(8);
            postDelayed(this, 75);
        }
    };

    FloatingKeyboard(Game game, FrameLayout parent) {
        super(game);
        this.game = game;
        this.parent = parent;
        setOrientation(VERTICAL);
        setPadding(dp(3), dp(2), dp(3), dp(3));
        setBackground(shape(0xf2d4d9e1, 9));
        setElevation(dp(8));
        setClickable(true);
        setVisibility(GONE);
        parent.addView(this, new FrameLayout.LayoutParams(1, 1, Gravity.TOP | Gravity.LEFT));
        parent.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> resize());
        build();
    }

    void toggle() {
        if (getVisibility() == VISIBLE) {
            setVisibility(GONE);
        } else {
            shift = false;
            build();
            resize();
            bringToFront();
            setVisibility(VISIBLE);
        }
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private GradientDrawable shape(int color, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(color);
        d.setCornerRadius(dp(radius));
        return d;
    }

    private void resize() {
        int w = Math.min(dp(large ? 420 : 310), parent.getWidth() - dp(8));
        int h = Math.min(dp(large ? 270 : 220), parent.getHeight() - dp(8));
        if (w <= 0 || h <= 0) return;
        if (getLayoutParams().width != w || getLayoutParams().height != h) {
            getLayoutParams().width = w;
            getLayoutParams().height = h;
            requestLayout();
        }
        setTranslationX(x * (parent.getWidth() - w));
        setTranslationY(y * (parent.getHeight() - h));
    }

    private LinearLayout row() {
        LinearLayout row = new LinearLayout(game);
        addView(row, new LayoutParams(LayoutParams.MATCH_PARENT, 0, 1));
        return row;
    }

    private TextView key(LinearLayout row, String label, float weight, Runnable press) {
        TextView v = new TextView(game);
        v.setGravity(Gravity.CENTER);
        v.setSingleLine();
        v.setIncludeFontPadding(false);
        v.setText(label);
        v.setTextSize(label.length() > 1 ? 12 : 16);
        v.setTextColor(0xff19212e);
        android.graphics.drawable.StateListDrawable bg = new android.graphics.drawable.StateListDrawable();
        bg.addState(new int[]{android.R.attr.state_pressed}, shape(0xff93d8ff, 5));
        bg.addState(new int[0], shape(weight > 1 && weight < 3 ? 0xffbac5d2 : 0xffffffff, 5));
        v.setBackground(bg);
        v.setOnClickListener(view -> press.run());
        LayoutParams lp = new LayoutParams(0, LayoutParams.MATCH_PARENT, weight);
        lp.setMargins(dp(1), dp(2), dp(1), dp(2));
        row.addView(v, lp);
        return v;
    }

    private void send(int vk) {
        if (shift) {
            game.sendKeys(new short[]{VK_LSHIFT, (short) vk});
            shift = false;
            build();
        } else {
            game.sendKeys(new short[]{(short) vk});
        }
    }

    private void letters(LinearLayout row, String keys) {
        for (char vk : keys.toCharArray()) {
            key(row, String.valueOf(shift ? vk : Character.toLowerCase(vk)), 1, () -> send(vk));
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private void build() {
        removeCallbacks(repeatDelete);
        removeAllViews();
        LinearLayout top = row();
        key(top, "Esc", 1.4f, () -> send(27));
        key(top, "Tab", 1.4f, () -> send(9));
        TextView grip = key(top, "━━", 4, () -> {});
        grip.setBackgroundColor(0);
        grip.setContentDescription("拖动键盘");
        grip.setOnTouchListener((v, e) -> {
            if (e.getActionMasked() == MotionEvent.ACTION_DOWN) {
                dx = e.getRawX() - getTranslationX();
                dy = e.getRawY() - getTranslationY();
            } else if (e.getActionMasked() == MotionEvent.ACTION_MOVE) {
                x = Math.max(0, Math.min(1, (e.getRawX() - dx) / Math.max(1, parent.getWidth() - getWidth())));
                y = Math.max(0, Math.min(1, (e.getRawY() - dy) / Math.max(1, parent.getHeight() - getHeight())));
                resize();
            }
            return true;
        });
        key(top, large ? "缩小" : "放大", 1.6f, () -> { large = !large; resize(); });
        key(top, "×", 1.4f, this::toggle).setContentDescription("关闭键盘");

        LinearLayout numbers = row();
        for (int i = 0; i < 10; i++) {
            char vk = "1234567890".charAt(i);
            key(numbers, String.valueOf(shift ? "!@#$%^&*()".charAt(i) : vk), 1, () -> send(vk));
        }
        letters(row(), "QWERTYUIOP");
        LinearLayout middle = row();
        middle.setPadding(dp(14), 0, dp(14), 0);
        letters(middle, "ASDFGHJKL");
        LinearLayout bottom = row();
        TextView up = key(bottom, "⇧", 1.5f, () -> { shift = !shift; build(); });
        up.setContentDescription("Shift");
        if (shift) up.setBackground(shape(0xff93d8ff, 5));
        letters(bottom, "ZXCVBNM");
        TextView del = key(bottom, "⌫", 1.5f, () -> send(8));
        del.setContentDescription("退格");
        del.setOnLongClickListener(v -> { repeatDelete.run(); return true; });
        del.setOnTouchListener((v, e) -> {
            if (e.getActionMasked() == MotionEvent.ACTION_UP || e.getActionMasked() == MotionEvent.ACTION_CANCEL)
                removeCallbacks(repeatDelete);
            return false;
        });
        LinearLayout space = row();
        key(space, "输入法", 2, () -> game.sendKeys(new short[]{VK_LWIN, VK_SPACE}))
                .setContentDescription("切换电脑输入法，Win + 空格");
        key(space, shift ? "<" : ",", 1, () -> send(0xbc));
        key(space, "空格", 3, () -> send(VK_SPACE));
        key(space, shift ? ">" : ".", 1, () -> send(0xbe));
        key(space, shift ? "?" : "/", 1, () -> send(0xbf));
        key(space, "回车", 2, () -> send(13)).setBackground(shape(0xff9be5ff, 5));
    }

    @Override protected void onDetachedFromWindow() {
        removeCallbacks(repeatDelete);
        super.onDetachedFromWindow();
    }
}
