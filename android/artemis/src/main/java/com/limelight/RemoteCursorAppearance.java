package com.limelight;

import android.content.Context;
import android.content.SharedPreferences;
import android.content.res.ColorStateList;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.SeekBar;
import android.widget.TextView;

import com.limelight.nvstream.http.NvHTTP;

import java.io.IOException;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/** Uses the already-paired HTTPS connection. Never switches Windows cursors. */
final class RemoteCursorAppearance {
    private static final String[] COLORS = {"original", "ffffff", "40c9ff", "ff9d42", "f472d0"};
    private static final String[] LABELS = {"原色", "白色", "亮蓝", "橙色", "粉色"};
    private static final int[] DETECT_RETRY_DELAYS_MS = {0, 400, 1000, 1800, 3000, 5000};
    private final Game game;
    private final NvHTTP http;
    private final SharedPreferences prefs;
    private final String prefix;
    private final ScheduledThreadPoolExecutor io = new ScheduledThreadPoolExecutor(1);
    private ScheduledFuture<?> queued;
    private ScheduledFuture<?> detectTask;
    private boolean supported;
    private boolean closed;
    private int scale;
    private int color;

    RemoteCursorAppearance(Game game, NvHTTP http, String verifiedHostId) {
        this.game = game;
        this.http = http;
        // Do not share preferences between different remote hosts.
        prefix = verifiedHostId == null || verifiedHostId.isEmpty() ? null : verifiedHostId + ".";
        prefs = game.getSharedPreferences("yuan_stream_cursor", Context.MODE_PRIVATE);
        scale = prefix == null ? 100 : Math.max(50, Math.min(200, prefs.getInt(prefix + "scale", 100)));
        color = prefix == null ? 0 : Math.max(0, Math.min(COLORS.length - 1, prefs.getInt(prefix + "color", 0)));
        io.setRemoveOnCancelPolicy(true);
    }

    boolean isSupported() {
        return supported && !closed;
    }

    void detect() {
        scheduleDetectAttempt(0, false);
    }

    void probeNow() {
        if (closed || supported) return;
        // Do not cancel an active probe just to push it out to 5s.
        if (detectTask != null && !detectTask.isDone()) return;
        scheduleDetectAttempt(0, true);
    }

    private void scheduleDetectAttempt(int attempt, boolean singleShot) {
        if (closed || supported || attempt >= DETECT_RETRY_DELAYS_MS.length) return;
        final int delayMs = singleShot ? 0 : DETECT_RETRY_DELAYS_MS[attempt];
        if (detectTask != null) detectTask.cancel(false);
        detectTask = io.schedule(() -> {
            if (closed || supported) return;
            boolean compatible = false;
            try {
                compatible = http.hasYuanCursorStyle();
            } catch (IOException ignored) {
                // Capture backend may still be initializing right after stream start.
            }
            if (closed) return;
            if (compatible) {
                game.runOnUiThread(() -> {
                    if (closed) return;
                    supported = true;
                    if (scale != 100 || color != 0) queueUpdate();
                });
            } else if (!singleShot && attempt + 1 < DETECT_RETRY_DELAYS_MS.length) {
                scheduleDetectAttempt(attempt + 1, false);
            }
        }, delayMs, TimeUnit.MILLISECONDS);
    }

    void show(Context context) {
        if (!isSupported() || game.isFinishing()) return;
        final StreamDialogs.Palette palette = StreamDialogs.Palette.of(context);
        final LinearLayout content = new LinearLayout(context);
        content.setOrientation(LinearLayout.VERTICAL);
        final TextView caption = new TextView(context);
        caption.setTextColor(palette.ink);
        caption.setText("指针大小  " + scale + "%");
        content.addView(caption);
        final SeekBar size = new SeekBar(context);
        size.setMax(150);
        size.setProgress(scale - 50);
        size.setContentDescription("手机画面指针大小");
        final ColorStateList monoTint = ColorStateList.valueOf(palette.ink);
        size.setThumbTintList(monoTint);
        size.setProgressTintList(monoTint);
        content.addView(size);
        size.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override public void onProgressChanged(SeekBar bar, int progress, boolean fromUser) {
                if (!fromUser) return;
                scale = 50 + progress;
                caption.setText("指针大小  " + scale + "%");
                queueUpdate();
            }
            @Override public void onStartTrackingTouch(SeekBar bar) {}
            @Override public void onStopTrackingTouch(SeekBar bar) { queueUpdate(); }
        });
        final RadioGroup colors = new RadioGroup(context);
        colors.setOrientation(LinearLayout.VERTICAL);
        for (int i = 0; i < LABELS.length; ++i) {
            final RadioButton button = new RadioButton(context);
            button.setId(i + 1);
            button.setText(LABELS[i]);
            button.setTextColor(palette.ink);
            button.setButtonTintList(monoTint);
            colors.addView(button);
        }
        colors.check(color + 1);
        colors.setOnCheckedChangeListener((group, checked) -> {
            if (checked < 1 || checked > COLORS.length) return;
            color = checked - 1;
            queueUpdate();
        });
        content.addView(colors);
        StreamDialogs.showCustom(context, "光标外观", "只调整手机画面里的光标。",
                content, null, null, "完成", null, null);
    }

    private void queueUpdate() {
        if (!isSupported()) return;
        final int requestedScale = scale;
        final int requestedColor = color;
        if (queued != null) queued.cancel(false);
        queued = io.schedule(() -> {
            boolean applied;
            try {
                applied = http.setYuanCursorStyle(requestedScale, COLORS[requestedColor]);
            } catch (IOException ignored) {
                applied = false;
            }
            final boolean success = applied;
            game.runOnUiThread(() -> {
                if (closed || scale != requestedScale || color != requestedColor) return;
                if (success) {
                    if (prefix != null) prefs.edit().putInt(prefix + "scale", scale)
                            .putInt(prefix + "color", color).apply();
                } else {
                    android.widget.Toast.makeText(game, "电脑端没有应用光标外观，请检查远控连接。",
                            android.widget.Toast.LENGTH_SHORT).show();
                }
            });
        }, 65, TimeUnit.MILLISECONDS);
    }

    void close() {
        closed = true;
        if (detectTask != null) detectTask.cancel(false);
        if (queued != null) queued.cancel(false);
        io.shutdownNow();
    }
}
