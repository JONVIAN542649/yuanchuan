package com.limelight;

import android.app.AlertDialog;
import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.InsetDrawable;
import android.graphics.drawable.StateListDrawable;
import android.util.DisplayMetrics;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import androidx.core.graphics.PathParser;

import java.util.function.IntConsumer;

/** Grok high-contrast monochrome dialog styling shared by Artemis in-stream overlays. */
final class StreamDialogs {
    private StreamDialogs() {}

    static final class Palette {
        final boolean dark;
        final int cardBg;
        final int border;
        final int divider;
        final int ink;
        final int subtle;
        final int body;
        final int rowPressed;
        final int rowSelected;
        final int primaryBg;
        final int primaryBgPressed;
        final int primaryInk;
        final int secondaryBg;
        final int secondaryBgPressed;
        final int secondaryBorder;
        final int secondaryInk;
        final int badgeStroke;

        private Palette(boolean dark) {
            this.dark = dark;
            if (dark) {
                cardBg = 0xFF141414;
                border = 0xFF262626;
                divider = 0xFF242424;
                ink = 0xFFF5F5F5;
                subtle = 0xFF8E8E93;
                body = 0xFFC7C7CC;
                rowPressed = 0xFF222224;
                rowSelected = 0xFF1C1C1E;
                primaryBg = 0xFFFFFFFF;
                primaryBgPressed = 0xFFE5E5E7;
                primaryInk = 0xFF0D0D0D;
                secondaryBg = 0xFF1C1C1E;
                secondaryBgPressed = 0xFF2A2A2C;
                secondaryBorder = 0xFF323234;
                secondaryInk = 0xFFF5F5F5;
                badgeStroke = 0xFF3A3A3C;
            } else {
                cardBg = 0xFFFFFFFF;
                border = 0xFFE8E8E8;
                divider = 0xFFEFEFEF;
                ink = 0xFF0D0D0D;
                subtle = 0xFF6E6E73;
                body = 0xFF4A4A4F;
                rowPressed = 0xFFEFEFF2;
                rowSelected = 0xFFF4F4F4;
                primaryBg = 0xFF0D0D0D;
                primaryBgPressed = 0xFF262626;
                primaryInk = 0xFFFFFFFF;
                secondaryBg = 0xFFF4F4F4;
                secondaryBgPressed = 0xFFE6E6E6;
                secondaryBorder = 0xFFE0E0E0;
                secondaryInk = 0xFF0D0D0D;
                badgeStroke = 0xFFD1D1D6;
            }
        }

        static Palette of(Context ctx) {
            int mode = ctx.getResources().getConfiguration().uiMode;
            boolean isDark = (mode & Configuration.UI_MODE_NIGHT_MASK)
                    == Configuration.UI_MODE_NIGHT_YES;
            return new Palette(isDark);
        }
    }

    static int dp(Context ctx, int value) {
        return Math.round(value * ctx.getResources().getDisplayMetrics().density);
    }

    private static GradientDrawable roundedRect(int fill, int strokeColor, int strokeWidthPx, int radiusPx) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(fill);
        d.setCornerRadius(radiusPx);
        if (strokeWidthPx > 0) {
            d.setStroke(strokeWidthPx, strokeColor);
        }
        return d;
    }

    static Drawable makeRowBackground(Context ctx, Palette p, boolean selected) {
        int radius = dp(ctx, 12);
        StateListDrawable states = new StateListDrawable();
        states.addState(new int[]{android.R.attr.state_pressed},
                roundedRect(p.rowPressed, 0, 0, radius));
        states.addState(new int[]{},
                roundedRect(selected ? p.rowSelected : Color.TRANSPARENT, 0, 0, radius));
        return states;
    }

    private static Drawable makePillBackground(Context ctx, int normalFill, int pressedFill,
            int strokeColor, int strokeWidthPx) {
        int radius = dp(ctx, 999);
        StateListDrawable states = new StateListDrawable();
        states.addState(new int[]{android.R.attr.state_pressed},
                roundedRect(pressedFill, strokeColor, strokeWidthPx, radius));
        states.addState(new int[]{},
                roundedRect(normalFill, strokeColor, strokeWidthPx, radius));
        return states;
    }

    static View makeDivider(Context ctx, Palette p) {
        View line = new View(ctx);
        line.setBackgroundColor(p.divider);
        line.setLayoutParams(new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, Math.max(1, dp(ctx, 1))));
        return line;
    }

    static final class VectorIconView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path path;
        private final int sidePx;

        VectorIconView(Context ctx, String pathData, int color) {
            super(ctx);
            this.path = PathParser.createPathFromPathData(pathData);
            this.sidePx = dp(ctx, 18);
            paint.setColor(color);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeCap(Paint.Cap.ROUND);
            paint.setStrokeJoin(Paint.Join.ROUND);
            paint.setStrokeWidth(1.8f);
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            if (path == null) return;
            canvas.save();
            canvas.translate((getWidth() - sidePx) / 2f, (getHeight() - sidePx) / 2f);
            canvas.scale(sidePx / 24f, sidePx / 24f);
            canvas.drawPath(path, paint);
            canvas.restore();
        }
    }

    static VectorIconView makeVectorIcon(Context ctx, String pathData, int color) {
        return new VectorIconView(ctx, pathData, color);
    }

    static final class CheckBoxMarkView extends View {
        private final Palette p;
        private final Paint boxPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint checkPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final Path checkPath = new Path();
        private boolean checked;

        CheckBoxMarkView(Context ctx, Palette p, boolean checked) {
            super(ctx);
            this.p = p;
            this.checked = checked;
            checkPaint.setStyle(Paint.Style.STROKE);
            checkPaint.setStrokeCap(Paint.Cap.ROUND);
            checkPaint.setStrokeJoin(Paint.Join.ROUND);
        }

        void setChecked(boolean checked) {
            if (this.checked != checked) {
                this.checked = checked;
                invalidate();
            }
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float w = getWidth();
            float h = getHeight();
            float side = Math.min(w, h) - dp(getContext(), 2);
            float left = (w - side) / 2f;
            float top = (h - side) / 2f;
            float radius = dp(getContext(), 6);
            rect.set(left, top, left + side, top + side);

            if (checked) {
                boxPaint.setStyle(Paint.Style.FILL);
                boxPaint.setColor(p.primaryBg);
                canvas.drawRoundRect(rect, radius, radius, boxPaint);

                checkPaint.setColor(p.primaryInk);
                checkPaint.setStrokeWidth(Math.max(2f, side * 0.11f));
                checkPath.reset();
                checkPath.moveTo(left + side * 0.26f, top + side * 0.52f);
                checkPath.lineTo(left + side * 0.44f, top + side * 0.70f);
                checkPath.lineTo(left + side * 0.75f, top + side * 0.34f);
                canvas.drawPath(checkPath, checkPaint);
            } else {
                boxPaint.setStyle(Paint.Style.STROKE);
                boxPaint.setStrokeWidth(Math.max(1.5f, dp(getContext(), 1) * 1.4f));
                boxPaint.setColor(p.badgeStroke);
                canvas.drawRoundRect(rect, radius, radius, boxPaint);
            }
        }
    }

    static CheckBoxMarkView makeCheckMark(Context ctx, Palette p, boolean checked) {
        return new CheckBoxMarkView(ctx, p, checked);
    }

    static final class RadioMarkView extends View {
        private final Palette p;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final boolean selected;

        RadioMarkView(Context ctx, Palette p, boolean selected) {
            super(ctx);
            this.p = p;
            this.selected = selected;
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            float cx = getWidth() / 2f;
            float cy = getHeight() / 2f;
            float outerR = Math.min(cx, cy) - dp(getContext(), 1);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(selected ? dp(getContext(), 2) : Math.max(1.5f, dp(getContext(), 1) * 1.4f));
            paint.setColor(selected ? p.ink : p.badgeStroke);
            canvas.drawCircle(cx, cy, outerR, paint);
            if (selected) {
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(p.ink);
                canvas.drawCircle(cx, cy, outerR * 0.45f, paint);
            }
        }
    }

    static View makeHelpBadge(Context ctx, Palette p, String description, View.OnClickListener onClick) {
        TextView info = new TextView(ctx);
        info.setText("?");
        info.setGravity(Gravity.CENTER);
        info.setTextColor(p.subtle);
        info.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        info.setTypeface(Typeface.DEFAULT_BOLD);
        int pad = dp(ctx, 8);
        GradientDrawable circle = roundedRect(Color.TRANSPARENT, p.badgeStroke,
                Math.max(1, dp(ctx, 1)), dp(ctx, 12));
        info.setBackground(new InsetDrawable(circle, pad));
        info.setContentDescription(description);
        info.setOnClickListener(onClick);
        return info;
    }

    private static final class MaxHeightScrollView extends ScrollView {
        private final int maxHeightPx;

        MaxHeightScrollView(Context ctx, int maxHeightPx) {
            super(ctx);
            this.maxHeightPx = maxHeightPx;
        }

        @Override
        protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
            int capped = MeasureSpec.makeMeasureSpec(maxHeightPx, MeasureSpec.AT_MOST);
            super.onMeasure(widthMeasureSpec, capped);
        }
    }

    private static TextView makePillButton(Context ctx, String label, boolean primary, Palette p,
            View.OnClickListener onClick) {
        TextView btn = new TextView(ctx);
        btn.setText(label);
        btn.setGravity(Gravity.CENTER);
        btn.setSingleLine(true);
        btn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        btn.setTypeface(Typeface.DEFAULT_BOLD);
        btn.setTextColor(primary ? p.primaryInk : p.secondaryInk);
        btn.setPadding(dp(ctx, 18), 0, dp(ctx, 18), 0);
        btn.setMinHeight(dp(ctx, 38));
        btn.setBackground(primary
                ? makePillBackground(ctx, p.primaryBg, p.primaryBgPressed, 0, 0)
                : makePillBackground(ctx, p.secondaryBg, p.secondaryBgPressed,
                        p.secondaryBorder, Math.max(1, dp(ctx, 1))));
        btn.setOnClickListener(onClick);
        return btn;
    }

    static AlertDialog showCustom(
            Context ctx,
            String title,
            String subtitle,
            View bodyContent,
            String secondaryLabel,
            Runnable onSecondary,
            String primaryLabel,
            Runnable onPrimary,
            Runnable onCancel) {
        Palette p = Palette.of(ctx);
        DisplayMetrics dm = ctx.getResources().getDisplayMetrics();

        LinearLayout card = new LinearLayout(ctx);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setBackground(roundedRect(p.cardBg, p.border, Math.max(1, dp(ctx, 1)), dp(ctx, 20)));
        card.setElevation(dp(ctx, 12));
        card.setClipToOutline(true);

        // Header
        LinearLayout header = new LinearLayout(ctx);
        header.setOrientation(LinearLayout.VERTICAL);
        header.setPadding(dp(ctx, 20), dp(ctx, 18), dp(ctx, 20), dp(ctx, 12));

        TextView titleView = new TextView(ctx);
        titleView.setText(title);
        titleView.setTextColor(p.ink);
        titleView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
        titleView.setTypeface(Typeface.DEFAULT_BOLD);
        header.addView(titleView);

        if (subtitle != null && !subtitle.isEmpty()) {
            TextView subView = new TextView(ctx);
            subView.setText(subtitle);
            subView.setTextColor(p.subtle);
            subView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
            LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            subLp.topMargin = dp(ctx, 3);
            header.addView(subView, subLp);
        }
        card.addView(header);
        card.addView(makeDivider(ctx, p));

        // Scrollable body
        int maxBodyHeight = Math.max(dp(ctx, 120), dm.heightPixels - dp(ctx, 164));
        MaxHeightScrollView scroll = new MaxHeightScrollView(ctx, maxBodyHeight);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.addView(bodyContent);
        card.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        final AlertDialog[] holder = new AlertDialog[1];

        // Footer
        if (secondaryLabel != null || primaryLabel != null) {
            card.addView(makeDivider(ctx, p));
            LinearLayout footer = new LinearLayout(ctx);
            footer.setOrientation(LinearLayout.HORIZONTAL);
            footer.setGravity(Gravity.CENTER_VERTICAL | Gravity.END);
            footer.setPadding(dp(ctx, 16), dp(ctx, 12), dp(ctx, 16), dp(ctx, 12));

            if (secondaryLabel != null) {
                TextView secBtn = makePillButton(ctx, secondaryLabel, false, p, v -> {
                    if (holder[0] != null) holder[0].dismiss();
                    if (onSecondary != null) onSecondary.run();
                });
                footer.addView(secBtn, new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT, dp(ctx, 38)));

                if (primaryLabel != null) {
                    View spacer = new View(ctx);
                    footer.addView(spacer, new LinearLayout.LayoutParams(dp(ctx, 10), 1));
                }
            }

            if (primaryLabel != null) {
                TextView priBtn = makePillButton(ctx, primaryLabel, true, p, v -> {
                    if (holder[0] != null) holder[0].dismiss();
                    if (onPrimary != null) onPrimary.run();
                });
                footer.addView(priBtn, new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT, dp(ctx, 38)));
            }
            card.addView(footer);
        }

        AlertDialog.Builder builder = new AlertDialog.Builder(ctx).setView(card);
        if (onCancel != null) {
            builder.setOnCancelListener(d -> onCancel.run());
        }
        AlertDialog dialog = builder.create();
        holder[0] = dialog;
        dialog.show();

        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.setDimAmount(0.62f);
            window.setGravity(Gravity.CENTER);
            int targetWidth = Math.min(dp(ctx, 360), dm.widthPixels - dp(ctx, 32));
            window.setLayout(targetWidth, WindowManager.LayoutParams.WRAP_CONTENT);
        }
        return dialog;
    }

    static AlertDialog showMessage(Context ctx, String title, String message, String okLabel, Runnable onOk) {
        Palette p = Palette.of(ctx);
        TextView tv = new TextView(ctx);
        tv.setText(message);
        tv.setTextColor(p.body);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        tv.setLineSpacing(0f, 1.35f);
        tv.setPadding(dp(ctx, 20), dp(ctx, 16), dp(ctx, 20), dp(ctx, 16));
        return showCustom(ctx, title, null, tv, null, null, okLabel, onOk, null);
    }

    static AlertDialog showConfirm(
            Context ctx,
            String title,
            String message,
            String cancelLabel,
            String confirmLabel,
            Runnable onConfirm) {
        Palette p = Palette.of(ctx);
        TextView tv = new TextView(ctx);
        tv.setText(message);
        tv.setTextColor(p.body);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        tv.setLineSpacing(0f, 1.35f);
        tv.setPadding(dp(ctx, 20), dp(ctx, 16), dp(ctx, 20), dp(ctx, 16));
        return showCustom(ctx, title, null, tv, cancelLabel, null, confirmLabel, onConfirm, null);
    }

    static AlertDialog showList(
            Context ctx,
            String title,
            String subtitle,
            String[] labels,
            IntConsumer onSelect,
            String cancelLabel,
            Runnable onCancel) {
        Palette p = Palette.of(ctx);
        LinearLayout list = new LinearLayout(ctx);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setPadding(dp(ctx, 8), dp(ctx, 8), dp(ctx, 8), dp(ctx, 8));

        final AlertDialog[] holder = new AlertDialog[1];
        for (int i = 0; i < labels.length; i++) {
            final int idx = i;
            TextView row = new TextView(ctx);
            row.setText(labels[i]);
            row.setTextColor(p.ink);
            row.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(dp(ctx, 14), 0, dp(ctx, 14), 0);
            row.setMinHeight(dp(ctx, 46));
            row.setBackground(makeRowBackground(ctx, p, false));
            row.setOnClickListener(v -> {
                if (holder[0] != null) holder[0].dismiss();
                if (onSelect != null) onSelect.accept(idx);
            });
            list.addView(row, new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, dp(ctx, 46)));
        }

        holder[0] = showCustom(ctx, title, subtitle, list, cancelLabel, onCancel, null, null, onCancel);
        return holder[0];
    }

    static AlertDialog showSingleChoice(
            Context ctx,
            String title,
            String subtitle,
            String[] labels,
            int checkedIndex,
            IntConsumer onSelect,
            String cancelLabel) {
        Palette p = Palette.of(ctx);
        LinearLayout list = new LinearLayout(ctx);
        list.setOrientation(LinearLayout.VERTICAL);
        list.setPadding(dp(ctx, 8), dp(ctx, 8), dp(ctx, 8), dp(ctx, 8));

        final AlertDialog[] holder = new AlertDialog[1];
        for (int i = 0; i < labels.length; i++) {
            final int idx = i;
            boolean selected = (i == checkedIndex);

            LinearLayout row = new LinearLayout(ctx);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(dp(ctx, 14), 0, dp(ctx, 14), 0);
            row.setBackground(makeRowBackground(ctx, p, selected));
            row.setOnClickListener(v -> {
                if (holder[0] != null) holder[0].dismiss();
                if (onSelect != null) onSelect.accept(idx);
            });

            RadioMarkView radio = new RadioMarkView(ctx, p, selected);
            LinearLayout.LayoutParams radioLp = new LinearLayout.LayoutParams(dp(ctx, 18), dp(ctx, 18));
            radioLp.rightMargin = dp(ctx, 12);
            row.addView(radio, radioLp);

            TextView label = new TextView(ctx);
            label.setText(labels[i]);
            label.setTextColor(p.ink);
            label.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
            if (selected) label.setTypeface(Typeface.DEFAULT_BOLD);
            row.addView(label, new LinearLayout.LayoutParams(
                    0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

            list.addView(row, new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, dp(ctx, 46)));
        }

        holder[0] = showCustom(ctx, title, subtitle, list, cancelLabel, null, null, null, null);
        return holder[0];
    }
}
