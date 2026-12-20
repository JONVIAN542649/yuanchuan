package com.limelight;

import com.limelight.ui.StreamContainer;

import android.annotation.SuppressLint;
import android.app.AlertDialog;
import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import androidx.core.graphics.PathParser;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.Window;
import android.view.WindowManager;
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

    private enum Page { COMMON, CLOSED }
    private boolean dark;
    private AlertDialog dialog;
    private static final int ROW = 38;
    private static final String PINNED = "pinned";
    private final Game game;
    private final FrameLayout parent;
    private final SharedPreferences settings;
    private final Supplier<List<Action>> actions;
    private final Set<String> pinned;
    private final ScrollView scroll;
    private final LinearLayout rows;
    private final Icon handle;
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
                new HashSet<>(Arrays.asList("ime", "zoom", "rotate", "copy", "paste", "hud"))));
        if (pinned.removeAll(Arrays.asList("selectionToPhone", "copyToPhone"))) pinned.add("copy");
        if (pinned.removeAll(Arrays.asList("pasteToPc", "copyToPc"))) pinned.add("paste");
        setOrientation(VERTICAL);
        updateTheme();
        setElevation(dp(3));
        setClickable(true);
        handle = new Icon("menu", "菜单");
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
        parent.addView(this, new FrameLayout.LayoutParams(dp(ROW), LayoutParams.WRAP_CONTENT,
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

    private void updateTheme() {
        int mode = getResources().getConfiguration().uiMode;
        dark = (mode & android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                == android.content.res.Configuration.UI_MODE_NIGHT_YES;
        GradientDrawable bg = shape(dark ? 0xff141414 : Color.WHITE, 14);
        bg.setStroke(Math.max(1, dp(1)), dark ? 0xff262626 : 0xffe8e8e8);
        setBackground(bg);
    }

    @Override protected void onConfigurationChanged(android.content.res.Configuration config) {
        super.onConfigurationChanged(config);
        updateTheme();
        show(page);
    }

    private final class Icon extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private Path path;

        Icon(String id, String label) {
            super(game);
            setContentDescription(label);
            setBackgroundResource(android.R.drawable.list_selector_background);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeCap(Paint.Cap.ROUND);
            paint.setStrokeJoin(Paint.Join.ROUND);
            paint.setStrokeWidth(1.8f);
            setIcon(id, false);
        }

        void setIcon(String id, boolean active) {
            path = PathParser.createPathFromPathData(iconPath(id));
            setSelected(active);
            paint.setColor(active == dark ? 0xff171717 : Color.WHITE);
            if (active) {
                int pad = dp(4);
                setBackground(new android.graphics.drawable.InsetDrawable(
                        shape(dark ? Color.WHITE : 0xff171717, 8), pad));
            } else {
                setBackgroundResource(android.R.drawable.list_selector_background);
            }
            invalidate();
        }

        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            int side = dp(21);
            canvas.translate((getWidth() - side) / 2f, (getHeight() - side) / 2f);
            canvas.scale(side / 24f, side / 24f);
            canvas.drawPath(path, paint);
        }
    }

    static String iconPath(String id) {
        switch (id) {
            case "menu": return "M4 6H20M4 12H20M4 18H20";
            case "collapse": return "M10 6L4 12L10 18M19 6L13 12L19 18";
            case "ime": return "M2 5H22V19H2ZM6 9h.2M10 9h.2M14 9h.2M18 9h.2M6 12h.2M10 12h.2M14 12h.2M18 12h.2M8 15H16";
            case "keyboard": return "M2 3H22V16H2ZM8 21H16M12 16V21M6 8H7M11 8H12M16 8H17M8 12H16";
            case "zoom": return "M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10M15 15L21 21M7 10H13M10 7V13";
            case "rotate": return "M3 9V4H8M3 4L6 7M21 15V20H16M21 20L18 17M4 14L14 4L20 10L10 20Z";
            case "copy": return "M8 8H21V21H8ZM16 5V3H3V16H5";
            case "paste": return "M8 5H4V21H20V5H16M8 3H16V7H8ZM8 12H16M8 16H14";
            case "hud": return "M3 18A10 10 0 1 1 21 18ZM12 15L17 9M6 12H7M12 7V8";
            case "quality": return "M3 5H21V19H3ZM7 9V15M11 9V15M7 12H11M14 9H16A3 3 0 0 1 16 15H14Z";
            case "mouse": return "M5 9A7 7 0 0 1 19 9V15A7 7 0 0 1 5 15ZM12 6V10";
            case "cursor": return "M5 3L19 13L12 14L9 21Z";
            case "keys": return "M3 5H21V19H3ZM8 14L12 10L16 14";
            case "shortcuts": return "M8 8H5A3 3 0 1 1 8 5V19A3 3 0 1 1 5 16H19A3 3 0 1 1 16 19V5A3 3 0 1 1 19 8Z";
            case "tasks": return "M3 3H21V21H3ZM7 16V11M12 16V7M17 16V13";
            case "more": return "M3 7H8M12 7H21M3 17H13M17 17H21M8 5H12V9H8ZM13 15H17V19H13Z";
            case "commands": return "M3 4H21V20H3ZM7 9L10 12L7 15M13 15H17";
            case "disconnect": return "M10 3H4V21H10M10 12H21M16 7L21 12L16 17";
            case "quit": return "M12 2V12M6 6A9 9 0 1 0 18 6";
            default: return "M4 12H5M11 12H12M18 12H19";
        }
    }

    private void help(Action action) {
        StreamDialogs.showMessage(game, action.label,
                action.id.equals("hud") ? game.performanceHelp() : action.help,
                "知道了", null);
    }

    private void run(Action action) {
        action.run.run();
        if (!game.isFinishing()) show(page);
    }

    void toggleAll() {
        if (dialog != null && dialog.isShowing()) {
            dialog.dismiss();
            return;
        }
        openMenu(false);
    }

    private void openMenu(boolean editing) {
        if (dialog != null && dialog.isShowing()) {
            dialog.dismiss();
        }
        StreamDialogs.Palette p = StreamDialogs.Palette.of(game);
        LinearLayout content = new LinearLayout(game);
        content.setOrientation(VERTICAL);
        content.setPadding(dp(8), dp(8), dp(8), dp(8));

        for (Action action : actions.get()) {
            if (!editing && "disconnect".equals(action.id)) {
                View divider = StreamDialogs.makeDivider(game, p);
                LayoutParams divLp = new LayoutParams(LayoutParams.MATCH_PARENT, Math.max(1, dp(1)));
                divLp.setMargins(dp(10), dp(6), dp(10), dp(6));
                content.addView(divider, divLp);
            }

            LinearLayout row = new LinearLayout(game);
            row.setOrientation(HORIZONTAL);
            row.setGravity(Gravity.CENTER_VERTICAL);
            row.setPadding(dp(12), 0, dp(4), 0);
            row.setBackground(StreamDialogs.makeRowBackground(game, p, false));

            if (editing) {
                boolean isChecked = pinned.contains(action.id);
                StreamDialogs.CheckBoxMarkView checkMark = StreamDialogs.makeCheckMark(game, p, isChecked);
                LayoutParams checkLp = new LayoutParams(dp(20), dp(20));
                checkLp.rightMargin = dp(12);
                row.addView(checkMark, checkLp);

                StreamDialogs.VectorIconView iconView = StreamDialogs.makeVectorIcon(game, iconPath(action.id), p.subtle);
                LayoutParams iconLp = new LayoutParams(dp(18), dp(18));
                iconLp.rightMargin = dp(10);
                row.addView(iconView, iconLp);

                TextView label = new TextView(game);
                label.setText(action.label);
                label.setTextColor(p.ink);
                label.setTextSize(15);
                row.addView(label, new LayoutParams(0, LayoutParams.WRAP_CONTENT, 1));

                row.setOnClickListener(v -> {
                    boolean next = !pinned.contains(action.id);
                    if (next) pinned.add(action.id);
                    else pinned.remove(action.id);
                    checkMark.setChecked(next);
                    settings.edit().putStringSet(PINNED, new HashSet<>(pinned)).apply();
                    show(page);
                });
            } else {
                StreamDialogs.VectorIconView iconView = StreamDialogs.makeVectorIcon(game, iconPath(action.id), p.ink);
                LayoutParams iconLp = new LayoutParams(dp(18), dp(18));
                iconLp.rightMargin = dp(12);
                row.addView(iconView, iconLp);

                TextView label = new TextView(game);
                String title = action.id.equals("hud")
                        ? (game.isHudVisible() ? "隐藏性能信息" : "显示性能信息") : action.label;
                label.setText(title);
                label.setTextColor(p.ink);
                label.setTextSize(15);
                LinearLayout copy = new LinearLayout(game);
                copy.setOrientation(LinearLayout.VERTICAL);
                copy.addView(label);
                if (action.help != null) {
                    TextView hint = new TextView(game);
                    hint.setText(action.help);
                    hint.setTextSize(11);
                    hint.setTextColor(p.subtle);
                    hint.setSingleLine();
                    hint.setEllipsize(android.text.TextUtils.TruncateAt.END);
                    copy.addView(hint);
                }
                row.addView(copy, new LayoutParams(0, LayoutParams.WRAP_CONTENT, 1));

                row.setOnClickListener(v -> {
                    if (dialog != null) dialog.dismiss();
                    post(() -> run(action));
                });
            }

            content.addView(row, new LayoutParams(LayoutParams.MATCH_PARENT, dp(46)));
        }

        if (editing) {
            dialog = StreamDialogs.showCustom(
                    game,
                    "选择左侧常用项",
                    "勾选后将固定显示在左侧悬浮条",
                    content,
                    null,
                    null,
                    "完成",
                    null,
                    null);
        } else {
            dialog = StreamDialogs.showCustom(
                    game,
                    "更多操作",
                    null,
                    content,
                    "自定义常用项",
                    () -> post(() -> openMenu(true)),
                    "关闭",
                    null,
                    null);
        }
        // 面板靠右放，不遮挡左侧悬浮条；点面板外（包括再点「更多」）即收回。
        if (dialog != null) {
            dialog.setCanceledOnTouchOutside(true);
            Window window = dialog.getWindow();
            if (window != null) {
                WindowManager.LayoutParams lp = window.getAttributes();
                lp.gravity = Gravity.LEFT | Gravity.CENTER_VERTICAL;
                // T33 修复：原来硬编码 dp(74) 假设悬浮条宽度永远是这个值，一旦安全区内边距、
                // 字体缩放或未来改宽度，这个数字就会跟实际悬浮条宽度对不上，继续遮挡「更多」。
                // 改成直接读悬浮条自己当前的真实 x 坐标 + 真实宽度，面板永远从条的右边缘开始，
                // 不管条本身现在实际多宽、在屏幕上被拖到哪个高度都对得上。
                lp.x = Math.round(getX() + getWidth());
                window.setAttributes(lp);
            }
        }
    }

    private void show(Page next) {
        page = next;
        rows.removeAllViews();
        footer.removeAllViews();
        boolean closed = next == Page.CLOSED;
        scroll.setVisibility(closed ? GONE : VISIBLE);
        footer.setVisibility(closed ? GONE : VISIBLE);
        handle.setIcon(closed ? "menu" : "collapse", false);
        handle.setContentDescription(closed ? "展开远控菜单，可拖动" : "收起远控菜单，可拖动");
        if (!closed) {
            for (Action action : actions.get()) {
                boolean zoom = action.id.equals("zoom") && game.isZoomModeEnabled();
                if (!pinned.contains(action.id) && !zoom) continue;
                Icon icon = new Icon(action.id, action.label);
                icon.setIcon(action.id, zoom || (action.id.equals("hud") && game.isHudVisible()));
                icon.setOnClickListener(v -> run(action));
                icon.setOnLongClickListener(v -> { help(action); return true; });
                rows.addView(icon, new LayoutParams(LayoutParams.MATCH_PARENT, dp(ROW)));
            }
            Icon more = new Icon("more", "更多操作");
            more.setOnClickListener(v -> toggleAll());
            more.setOnLongClickListener(v -> { openMenu(true); return true; });
            footer.addView(more, new LayoutParams(LayoutParams.MATCH_PARENT, dp(ROW)));
        }
        resize();
    }

    private void resize() {
        // Reuse the natural side bar. On narrower displays, fit the desktop beside the rail.
        if (parent.getWidth() > 0 && parent.getHeight() > 0) {
            StreamContainer stream = parent.findViewById(R.id.streamContainer);
            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) stream.getLayoutParams();
            int reserve = safeLeft + dp(ROW);
            int inset = stream.fitsBesideToolbar(parent.getWidth(), parent.getHeight(), reserve)
                    ? 0 : reserve;
            if (lp.leftMargin != inset) {
                lp.leftMargin = inset;
                lp.gravity = inset == 0 ? Gravity.CENTER : Gravity.LEFT | Gravity.CENTER_VERTICAL;
                stream.setLayoutParams(lp);
            }
        }
        int height = Math.max(0, parent.getHeight() - safeTop - safeBottom - dp(16 + ROW * 2));
        int listHeight = Math.min(height, rows.getChildCount() * dp(ROW));
        if (scroll.getLayoutParams().height != listHeight) {
            scroll.getLayoutParams().height = listHeight;
            scroll.requestLayout();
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
        setTranslationX(safeLeft + xRatio * travelX());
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
                if (travelX() > 0) xRatio = Math.min(1, Math.max(0, (originalX + dx - safeLeft) / travelX()));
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
