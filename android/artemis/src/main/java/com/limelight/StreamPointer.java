package com.limelight;

import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.*;
import android.graphics.drawable.Drawable;
import android.view.View;
import android.widget.*;
import com.limelight.nvstream.NvConnection;

/** Render in the streaming view's coordinates so pan/zoom follows the video. */
final class StreamPointer extends Drawable implements NvConnection.PointerObserver {
    private final View video;
    private final SharedPreferences prefs;
    private final int width, height;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path arrow = new Path();
    private float x = .5f, y = .5f;
    private int size, color;
    private boolean detached;

    StreamPointer(View view, int w, int h) {
        video = view;
        width = Math.max(1, w);
        height = Math.max(1, h);
        prefs = view.getContext().getSharedPreferences("stream_pointer", Context.MODE_PRIVATE);
        size = prefs.getInt("size", 24);
        color = prefs.getInt("color", Color.WHITE);
        arrow.moveTo(0,0);
        arrow.lineTo(.08f,.87f);
        arrow.lineTo(.25f,.67f);
        arrow.lineTo(.42f,1);
        arrow.lineTo(.56f,.93f);
        arrow.lineTo(.4f,.59f);
        arrow.lineTo(.69f,.57f);
        arrow.close();
        video.post(() -> {
            if (detached) return;
            setBounds(0,0,video.getWidth(),video.getHeight());
            video.getOverlay().add(this);
        });
    }

    public void detach() {
        detached = true;
        video.getOverlay().remove(this);
    }

    @Override public void update(int a, int b, int w, int h, boolean relative) {
        video.post(() -> {
            if (detached) return;
            float dx = (float)a / (w > 0 ? w : width);
            float dy = (float)b / (h > 0 ? h : height);
            x = Math.min(1,Math.max(0,relative ? x+dx : dx));
            y = Math.min(1,Math.max(0,relative ? y+dy : dy));
            setBounds(0,0,video.getWidth(),video.getHeight());
            invalidateSelf();
        });
    }

    @Override public void draw(Canvas canvas) {
        canvas.save();
        float pixels = size * video.getResources().getDisplayMetrics().density;
        canvas.translate(x * video.getWidth(),y * video.getHeight());
        canvas.scale(pixels,pixels);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(.085f);
        paint.setStrokeJoin(Paint.Join.ROUND);
        paint.setColor(color == Color.BLACK ? Color.WHITE : Color.BLACK);
        canvas.drawPath(arrow,paint);
        paint.setColor(color);
        paint.setStyle(Paint.Style.FILL);
        canvas.drawPath(arrow,paint);
        canvas.restore();
    }

    @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
    @Override public void setAlpha(int value) { paint.setAlpha(value); }
    @Override public void setColorFilter(ColorFilter filter) { paint.setColorFilter(filter); }

    void controls(Context c, LinearLayout parent, int ink) {
        TextView title = new TextView(c);
        title.setTextColor(ink);
        title.setText("指针大小  " + size);
        parent.addView(title);
        SeekBar bar = new SeekBar(c);
        bar.setMax(52);
        bar.setProgress(size-12);
        bar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            public void onStartTrackingTouch(SeekBar b) {}
            public void onStopTrackingTouch(SeekBar b) { prefs.edit().putInt("size",size).apply(); }
            public void onProgressChanged(SeekBar b, int v, boolean user) {
                size = 12 + v;
                title.setText("指针大小  " + size);
                invalidateSelf();
            }
        });
        parent.addView(bar);
        TextView label = new TextView(c);
        label.setTextColor(ink);
        label.setText("指针颜色");
        parent.addView(label);
        RadioGroup row = new RadioGroup(c);
        row.setOrientation(LinearLayout.HORIZONTAL);
        int[] colors = {Color.WHITE,Color.BLACK,0xffff5252,0xff35a7ff,0xffffcf35};
        String[] names = {"白","黑","红","蓝","黄"};
        for (int i=0;i<colors.length;i++) {
            int next = colors[i];
            RadioButton button = new RadioButton(c);
            button.setId(View.generateViewId());
            button.setText(names[i]);
            button.setTextColor(ink);
            row.addView(button);
            if (color == next) row.check(button.getId());
            button.setOnClickListener(v -> {
                color = next;
                prefs.edit().putInt("color",color).apply();
                invalidateSelf();
            });
        }
        parent.addView(row);
    }
}
