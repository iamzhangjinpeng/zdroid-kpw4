package com.zdroid.home;

import android.app.Activity;
import android.app.Dialog;
import android.content.DialogInterface;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.ColorMatrix;
import android.graphics.ColorMatrixColorFilter;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.TextUtils;
import android.util.DisplayMetrics;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/**
 * Kindle Paperwhite 4 bookshelf-grid launcher.
 * Pure paper-white + charcoal-black, 0 animations, monochrome-filtered icons.
 */
public class HomeActivity extends Activity {
    private static final String WEREAD_PKG = "com.tencent.weread.eink";
    private static final String PREFS = "zdroid_home";
    private static final String KEY_HINT_DISMISS_ELAPSED = "mem_hint_dismiss_elapsed";
    private static final String KEY_HINT_DISMISS_BOOT_MS = "mem_hint_dismiss_boot_ms";
    private static final int COLS = 3;

    private static final Set<String> HIDDEN_PKGS = new HashSet<String>();
    static {
        HIDDEN_PKGS.add("com.zdroid.home");
        HIDDEN_PKGS.add("com.veradroid.ime");
        HIDDEN_PKGS.add("com.android.htmlviewer");
        HIDDEN_PKGS.add("com.android.inputdevices");
        HIDDEN_PKGS.add("com.android.shell");
        HIDDEN_PKGS.add("com.android.settings");
        HIDDEN_PKGS.add("com.android.providers.downloads.ui");
    }

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private TextView mTimeView;
    private TextView mStatusView;
    private TextView mCountView;
    private TextView mBtnKindle;
    private LinearLayout mMemHintBar;
    private TextView mMemHintText;
    private TextView mBtnMemRestart;
    private TextView mBtnMemDismiss;
    private GridLayout mGrid;
    private Dialog mUninstallDialog;
    private boolean mUninstalling = false;
    private boolean mLaunching = false;
    private String mDefaultCountText = "ZDroid KPW4";
    private String mLastShelfSig = null;
    private Runnable mResetCountRunnable;
    private Runnable mResetKindleRunnable;
    private boolean mResumed = false;
    private boolean mHintActionInFlight = false;
    private boolean mHintInitialCheckDone = false;
    private boolean mLaunchedWeRead = false;
    private long mLastHintCheckMs = 0L;
    private int mHintRequestSeq = 0;
    private int mHintCooldownSec = 1800;
    private float mDensity = 2.0f;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        mDensity = getResources().getDisplayMetrics().density;

        // Start zero-polling inotify trigger service for top-swipe panel
        try {
            startService(new Intent(this, PanelTriggerService.class));
        } catch (Throwable ignored) {
        }

        buildUi();
    }

    @Override
    protected void onResume() {
        super.onResume();
        overridePendingTransition(0, 0);
        mResumed = true;
        if (mResetKindleRunnable != null) {
            mHandler.removeCallbacks(mResetKindleRunnable);
            mResetKindleRunnable = null;
        }
        if (mBtnKindle != null) {
            mBtnKindle.setText("返回 Kindle");
            mBtnKindle.setEnabled(true);
        }
        try {
            startService(new Intent(this, PanelTriggerService.class));
        } catch (Throwable ignored) {
        }
        HostBridge.writeForegroundPkg("com.zdroid.home");
        updateClock();
        refreshStatus();
        boolean fromWeRead = mLaunchedWeRead;
        mLaunchedWeRead = false;
        long nowMs = SystemClock.elapsedRealtime();
        if (fromWeRead || !mHintInitialCheckDone || nowMs - mLastHintCheckMs >= 60000L) {
            mHintInitialCheckDone = true;
            mLastHintCheckMs = nowMs;
            checkMemoryHint();
        }
        boolean reopen = mLaunching;
        mLaunching = false;
        if (reopen && mCountView != null && !mUninstalling) {
            mCountView.setText(mDefaultCountText);
            mCountView.invalidate();
        }
        populateShelf(reopen);
    }

    @Override
    protected void onPause() {
        mResumed = false;
        super.onPause();
    }

    @Override
    public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        mDensity = getResources().getDisplayMetrics().density;
        dismissUninstallDialog();
        populateShelf(true);
    }

    @Override
    protected void onDestroy() {
        mHandler.removeCallbacksAndMessages(null);
        mResetCountRunnable = null;
        mResetKindleRunnable = null;
        dismissUninstallDialog();
        super.onDestroy();
    }

    @Override
    public void onBackPressed() {
        // Launcher consumes Back so screen stays cleanly on bookshelf
    }

    private void buildUi() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.WHITE);

        // --- Top Kindle-style header ---
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(dp(20), dp(16), dp(20), dp(12));
        header.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                updateClock();
                refreshStatus();
            }
        });

        LinearLayout leftCol = new LinearLayout(this);
        leftCol.setOrientation(LinearLayout.VERTICAL);
        TextView brand = new TextView(this);
        brand.setText("应用");
        brand.setTextColor(0xFF111111);
        brand.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        brand.setTypeface(Typeface.DEFAULT_BOLD);
        leftCol.addView(brand);

        mTimeView = new TextView(this);
        mTimeView.setTextColor(0xFF555555);
        mTimeView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        mTimeView.setPadding(0, dp(2), 0, 0);
        leftCol.addView(mTimeView);

        LinearLayout.LayoutParams leftLp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f);
        header.addView(leftCol, leftLp);

        LinearLayout rightCol = new LinearLayout(this);
        rightCol.setOrientation(LinearLayout.VERTICAL);
        rightCol.setGravity(Gravity.END);

        mStatusView = new TextView(this);
        mStatusView.setText("电量 --%");
        mStatusView.setTextColor(0xFF111111);
        mStatusView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        mStatusView.setTypeface(Typeface.DEFAULT_BOLD);
        rightCol.addView(mStatusView);

        mCountView = new TextView(this);
        mCountView.setText("ZDroid KPW4");
        mCountView.setTextColor(0xFF444444);
        mCountView.setBackgroundColor(Color.WHITE);
        mCountView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        mCountView.setSingleLine(true);
        mCountView.setEllipsize(TextUtils.TruncateAt.END);
        mCountView.setMaxWidth(dp(260));
        mCountView.setPadding(0, dp(2), 0, 0);
        rightCol.addView(mCountView);

        header.addView(rightCol);
        root.addView(header);

        // Crisp 1dp divider
        root.addView(makeDivider(0xFF111111, dp(1)));

        // --- Memory hint bar (only shown when returning home after high WeRead memory) ---
        mMemHintBar = new LinearLayout(this);
        mMemHintBar.setOrientation(LinearLayout.HORIZONTAL);
        mMemHintBar.setGravity(Gravity.CENTER_VERTICAL);
        mMemHintBar.setPadding(dp(16), dp(8), dp(10), dp(8));
        mMemHintBar.setBackgroundColor(Color.WHITE);

        mMemHintText = new TextView(this);
        mMemHintText.setText("");
        mMemHintText.setTextColor(0xFF111111);
        mMemHintText.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        mMemHintText.setTypeface(Typeface.DEFAULT_BOLD);
        mMemHintText.setSingleLine(true);
        mMemHintText.setEllipsize(TextUtils.TruncateAt.END);
        mMemHintBar.addView(mMemHintText, new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        mBtnMemRestart = makeBottomButton("重启微信读书", true);
        mBtnMemRestart.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f);
        mBtnMemRestart.setSingleLine(true);
        mBtnMemRestart.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                closeWeReadFromHint();
            }
        });
        LinearLayout.LayoutParams restartLp = new LinearLayout.LayoutParams(dp(98), dp(34));
        restartLp.setMargins(dp(8), 0, dp(6), 0);
        mMemHintBar.addView(mBtnMemRestart, restartLp);

        mBtnMemDismiss = new TextView(this);
        mBtnMemDismiss.setText("×");
        mBtnMemDismiss.setTextColor(0xFF111111);
        mBtnMemDismiss.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        mBtnMemDismiss.setTypeface(Typeface.DEFAULT_BOLD);
        mBtnMemDismiss.setGravity(Gravity.CENTER);
        mBtnMemDismiss.setSingleLine(true);
        mBtnMemDismiss.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                dismissMemoryHint();
            }
        });
        mMemHintBar.addView(mBtnMemDismiss, new LinearLayout.LayoutParams(dp(34), dp(34)));

        mMemHintBar.setVisibility(View.GONE);
        root.addView(mMemHintBar);

        // --- Center 3-column Kindle bookshelf grid ---
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);

        mGrid = new GridLayout(this);
        mGrid.setColumnCount(COLS);
        mGrid.setPadding(dp(18), dp(22), dp(18), dp(18));
        scroll.addView(mGrid, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        LinearLayout.LayoutParams scrollLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1.0f);
        root.addView(scroll, scrollLp);

        // --- Bottom quick action bar ---
        root.addView(makeDivider(0xFFCCCCCC, dp(1)));

        LinearLayout bottomBar = new LinearLayout(this);
        bottomBar.setOrientation(LinearLayout.HORIZONTAL);
        bottomBar.setGravity(Gravity.CENTER_VERTICAL);
        bottomBar.setPadding(dp(18), dp(12), dp(18), dp(14));

        TextView btnRefresh = makeBottomButton("整屏全刷", false);
        btnRefresh.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                HostBridge.sendCmd("full");
            }
        });

        TextView btnPanel = makeBottomButton("控制面板", false);
        btnPanel.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                Intent i = new Intent(HomeActivity.this, PanelActivity.class);
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                        | Intent.FLAG_ACTIVITY_SINGLE_TOP
                        | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                startActivity(i);
                overridePendingTransition(0, 0);
            }
        });

        mBtnKindle = makeBottomButton("返回 Kindle", true);
        mBtnKindle.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                mBtnKindle.setText("正在返回…");
                mBtnKindle.setEnabled(false);
                if (mResetKindleRunnable != null) {
                    mHandler.removeCallbacks(mResetKindleRunnable);
                }
                HostBridge.sendCmdWithRetry("exit", new HostBridge.SendCallback() {
                    @Override
                    public void onSent(final boolean ok) {
                        mHandler.post(new Runnable() {
                            @Override
                            public void run() {
                                if (isFinishing() || isDestroyed()) return;
                                if (!ok) {
                                    mBtnKindle.setText("返回 Kindle");
                                    mBtnKindle.setEnabled(true);
                                    mCountView.setText("宿主守护未响应，请重试");
                                    mCountView.invalidate();
                                    return;
                                }
                                mResetKindleRunnable = new Runnable() {
                                    @Override
                                    public void run() {
                                        if (isFinishing() || isDestroyed()) return;
                                        mBtnKindle.setText("返回 Kindle");
                                        mBtnKindle.setEnabled(true);
                                    }
                                };
                                mHandler.postDelayed(mResetKindleRunnable, 2500L);
                            }
                        });
                    }
                });
            }
        });

        LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(0, dp(46), 1.0f);
        bottomBar.addView(btnRefresh, bLp);
        bottomBar.addView(makeHSpacer(dp(10)));
        bottomBar.addView(btnPanel, bLp);
        bottomBar.addView(makeHSpacer(dp(10)));
        bottomBar.addView(mBtnKindle, bLp);

        root.addView(bottomBar);
        setContentView(root);
    }

    private void populateShelf(boolean force) {
        final PackageManager pm = getPackageManager();
        Intent query = new Intent(Intent.ACTION_MAIN, null);
        query.addCategory(Intent.CATEGORY_LAUNCHER);
        List<ResolveInfo> raw = pm.queryIntentActivities(query, 0);
        List<ResolveInfo> apps = new ArrayList<ResolveInfo>();
        final Map<String, String> labels = new HashMap<String, String>();
        if (raw != null) {
            for (ResolveInfo ri : raw) {
                if (ri == null || ri.activityInfo == null) continue;
                String pkg = ri.activityInfo.packageName;
                if (pkg == null || HIDDEN_PKGS.contains(pkg)) continue;
                apps.add(ri);
                String key = pkg + "/" + ri.activityInfo.name;
                labels.put(key, WEREAD_PKG.equals(pkg) ? "微信读书" : String.valueOf(ri.loadLabel(pm)));
            }
        }

        Collections.sort(apps, new Comparator<ResolveInfo>() {
            @Override
            public int compare(ResolveInfo a, ResolveInfo b) {
                String pa = a.activityInfo.packageName;
                String pb = b.activityInfo.packageName;
                boolean wa = WEREAD_PKG.equals(pa);
                boolean wb = WEREAD_PKG.equals(pb);
                if (wa && !wb) return -1;
                if (!wa && wb) return 1;
                String la = labels.get(pa + "/" + a.activityInfo.name);
                String lb = labels.get(pb + "/" + b.activityInfo.name);
                if (la == null) la = "";
                if (lb == null) lb = "";
                return la.compareToIgnoreCase(lb);
            }
        });

        StringBuilder sig = new StringBuilder();
        for (ResolveInfo ri : apps) {
            String key = ri.activityInfo.packageName + "/" + ri.activityInfo.name;
            sig.append(key).append('=').append(labels.get(key)).append(';');
        }
        String newSig = sig.toString();
        if (!force && newSig.equals(mLastShelfSig)) {
            return;
        }
        mLastShelfSig = newSig;

        mGrid.removeAllViews();

        mDefaultCountText = apps.isEmpty()
                ? "共 0 个应用 · ZDroid KPW4"
                : "共 " + apps.size() + " 个应用 · 长按卸载";
        if (!mUninstalling) {
            mCountView.setText(mDefaultCountText);
        }

        if (apps.isEmpty()) {
            TextView empty = new TextView(this);
            empty.setText("暂无已安装阅读应用\n请将微信读书 APK 放入 zdroid-apks/ 后重启");
            empty.setTextColor(0xFF444444);
            empty.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
            empty.setGravity(Gravity.CENTER);
            empty.setPadding(dp(20), dp(60), dp(20), dp(20));
            GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
            lp.columnSpec = GridLayout.spec(0, COLS, 1.0f);
            lp.width = ViewGroup.LayoutParams.MATCH_PARENT;
            mGrid.addView(empty, lp);
            return;
        }

        DisplayMetrics dm = getResources().getDisplayMetrics();
        int availW = dm.widthPixels - dp(36) - dp(16) * (COLS - 1);
        int cardW = Math.max(dp(100), availW / COLS);
        int cardH = (int) (cardW * 1.46f); // Classic 2:3 Kindle book cover ratio

        // High-contrast monochrome filter for crisp e-ink rendering
        ColorMatrix cm = new ColorMatrix();
        cm.setSaturation(0f);
        ColorMatrixColorFilter monoFilter = new ColorMatrixColorFilter(cm);

        for (int idx = 0; idx < apps.size(); idx++) {
            final ResolveInfo ri = apps.get(idx);
            final String pkg = ri.activityInfo.packageName;
            final String cls = ri.activityInfo.name;
            final boolean isWeRead = WEREAD_PKG.equals(pkg);
            final String appLabel = labels.get(pkg + "/" + cls);
            final boolean isUserApp = (ri.activityInfo.applicationInfo != null)
                    && ((ri.activityInfo.applicationInfo.flags & ApplicationInfo.FLAG_SYSTEM) == 0);

            View card = buildBookCard(pm, ri, appLabel, isWeRead, cardW, cardH, monoFilter);
            card.setOnClickListener(new View.OnClickListener() {
                @Override
                public void onClick(View v) {
                    if (mUninstalling || mLaunching) return;
                    // 关闭微信读书期间只拦微信读书自己（避免启动与 force-stop 竞态），
                    // 其他 App 照常打开；拦截时给可见反馈，不再静默锁死整个书架。
                    if (mHintActionInFlight) {
                        if (isWeRead) showCountMessage("正在关闭微信读书，请稍候再点", 2000L);
                        return;
                    }
                    mLaunching = true;
                    showOpening(v, appLabel);
                    // 先让墨水屏画出「正在打开」，再启动。立刻 startActivity 会把这一帧盖掉。
                    mHandler.postDelayed(new Runnable() {
                        @Override
                        public void run() {
                            if (isFinishing() || isDestroyed()) return;
                            if (!launchApp(pkg, cls)) {
                                mLaunching = false;
                                if (mCountView != null) {
                                    mCountView.setText("无法打开「" + appLabel + "」");
                                    mCountView.invalidate();
                                }
                                populateShelf(true);
                            }
                        }
                    }, 320L);
                }
            });
            if (isUserApp) {
                card.setOnLongClickListener(new View.OnLongClickListener() {
                    @Override
                    public boolean onLongClick(View v) {
                        showUninstallDialog(pkg, appLabel, isWeRead);
                        return true;
                    }
                });
            }

            int col = idx % COLS;
            int row = idx / COLS;
            GridLayout.LayoutParams lp = new GridLayout.LayoutParams(
                    GridLayout.spec(row), GridLayout.spec(col));
            lp.width = cardW;
            lp.height = cardH;
            lp.setMargins(
                    col == 0 ? 0 : dp(8),
                    row == 0 ? 0 : dp(16),
                    col == COLS - 1 ? 0 : dp(8),
                    0);
            mGrid.addView(card, lp);
        }
    }

    private View buildBookCard(PackageManager pm, ResolveInfo ri, String label,
                               boolean isWeRead, int cardW, int cardH,
                               ColorMatrixColorFilter monoFilter) {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setGravity(Gravity.CENTER_HORIZONTAL);
        card.setPadding(dp(10), dp(16), dp(10), dp(14));

        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(6));
        bg.setStroke(dp(1.5f), 0xFF222222);
        card.setBackground(bg);

        // Top subtle badge for primary app
        TextView tag = new TextView(this);
        tag.setText(isWeRead ? "E-INK" : "APP");
        tag.setTextColor(0xFF666666);
        tag.setTextSize(TypedValue.COMPLEX_UNIT_SP, 9.5f);
        tag.setTypeface(Typeface.DEFAULT_BOLD);
        tag.setGravity(Gravity.CENTER);
        card.addView(tag);

        // Centered icon area
        LinearLayout iconBox = new LinearLayout(this);
        iconBox.setGravity(Gravity.CENTER);
        ImageView iv = new ImageView(this);
        try {
            Drawable d = ri.loadIcon(pm);
            if (d != null) {
                Drawable mut = d.mutate();
                mut.setColorFilter(monoFilter);
                iv.setImageDrawable(mut);
            }
        } catch (Throwable ignored) {
        }
        int iconSz = Math.min(dp(68), cardW / 2);
        iconBox.addView(iv, new LinearLayout.LayoutParams(iconSz, iconSz));
        LinearLayout.LayoutParams ibLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1.0f);
        card.addView(iconBox, ibLp);

        // Hairline separator matching Kindle cover typography
        View line = new View(this);
        line.setBackgroundColor(0xFFCCCCCC);
        LinearLayout.LayoutParams lineLp = new LinearLayout.LayoutParams(cardW / 2, dp(1));
        lineLp.setMargins(0, dp(4), 0, dp(10));
        card.addView(line, lineLp);

        // Book / App title
        TextView title = new TextView(this);
        title.setText(label);
        title.setTextColor(0xFF111111);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15.5f);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setGravity(Gravity.CENTER);
        title.setMaxLines(2);
        title.setEllipsize(TextUtils.TruncateAt.END);
        card.addView(title);

        // Subtitle
        TextView sub = new TextView(this);
        sub.setText(isWeRead ? "点击开始阅读" : "点击打开");
        sub.setTextColor(0xFF666666);
        sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f);
        sub.setGravity(Gravity.CENTER);
        sub.setPadding(0, dp(4), 0, 0);
        card.addView(sub);

        return card;
    }

    /** 点中的书封加粗黑框，副标题改为「正在打开」。保持白底，避免整卡涂黑。 */
    private void showOpening(View card, String label) {
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(6));
        bg.setStroke(dp(3), Color.BLACK);
        card.setBackground(bg);
        if (card instanceof ViewGroup) {
            markOpening((ViewGroup) card);
        }
        card.invalidate();
        if (mCountView != null) {
            mCountView.setText("正在打开「" + label + "」…");
            mCountView.invalidate();
        }
    }

    private void markOpening(ViewGroup group) {
        for (int i = 0; i < group.getChildCount(); i++) {
            View child = group.getChildAt(i);
            if (child instanceof TextView) {
                TextView tv = (TextView) child;
                CharSequence text = tv.getText();
                if ("点击开始阅读".contentEquals(text) || "点击打开".contentEquals(text)) {
                    tv.setText("正在打开");
                    tv.setTextColor(Color.BLACK);
                    tv.setTypeface(Typeface.DEFAULT_BOLD);
                }
            } else if (child instanceof ViewGroup) {
                markOpening((ViewGroup) child);
            }
        }
    }

    private void dismissUninstallDialog() {
        if (mUninstallDialog != null) {
            try {
                if (mUninstallDialog.isShowing()) {
                    mUninstallDialog.dismiss();
                }
            } catch (Throwable ignored) {
            }
            mUninstallDialog = null;
        }
    }

    private void showUninstallDialog(final String pkg, final String label, boolean isWeRead) {
        if (mUninstalling || isFinishing() || isDestroyed()) return;
        dismissUninstallDialog();

        final Dialog dlg = new Dialog(this);
        dlg.requestWindowFeature(Window.FEATURE_NO_TITLE);
        dlg.setCanceledOnTouchOutside(true);

        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(20), dp(18), dp(20), dp(18));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(8));
        bg.setStroke(dp(2), 0xFF111111);
        card.setBackground(bg);

        TextView title = new TextView(this);
        title.setText("卸载应用");
        title.setTextColor(0xFF111111);
        title.setTextSize(TypedValue.COMPLEX_UNIT_SP, 17);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        card.addView(title);

        View sep = makeDivider(0xFFCCCCCC, dp(1));
        LinearLayout.LayoutParams sepLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        sepLp.setMargins(0, dp(10), 0, dp(12));
        card.addView(sep, sepLp);

        TextView msg = new TextView(this);
        String body = isWeRead
                ? "确定要卸载「" + label + "」吗？\n本地登录态与离线书籍将被清除（云端书架重新登录后自动同步）。"
                : "确定要卸载「" + label + "」吗？\n该应用的本地数据将被清除，此操作不可撤销。";
        msg.setText(body);
        msg.setTextColor(0xFF222222);
        msg.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f);
        msg.setLineSpacing(dp(4), 1.0f);
        card.addView(msg);

        LinearLayout btnRow = new LinearLayout(this);
        btnRow.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams rowLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        rowLp.setMargins(0, dp(18), 0, 0);

        TextView btnCancel = makeBottomButton("取消", false);
        btnCancel.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                dismissUninstallDialog();
            }
        });
        btnRow.addView(btnCancel, new LinearLayout.LayoutParams(0, dp(42), 1.0f));
        btnRow.addView(makeHSpacer(dp(12)));

        TextView btnConfirm = makeBottomButton("确认卸载", true);
        btnConfirm.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                dismissUninstallDialog();
                startUninstall(pkg, label);
            }
        });
        btnRow.addView(btnConfirm, new LinearLayout.LayoutParams(0, dp(42), 1.0f));
        card.addView(btnRow, rowLp);

        DisplayMetrics dm = getResources().getDisplayMetrics();
        int dlgW = Math.min(dp(320), dm.widthPixels - dp(48));
        dlg.setContentView(card, new ViewGroup.LayoutParams(dlgW, ViewGroup.LayoutParams.WRAP_CONTENT));

        Window win = dlg.getWindow();
        if (win != null) {
            win.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            win.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            win.setDimAmount(0f);
            win.setWindowAnimations(0);
            win.setLayout(dlgW, ViewGroup.LayoutParams.WRAP_CONTENT);
        }

        dlg.setOnDismissListener(new DialogInterface.OnDismissListener() {
            @Override
            public void onDismiss(DialogInterface dialog) {
                if (mUninstallDialog == dlg) {
                    mUninstallDialog = null;
                }
            }
        });

        mUninstallDialog = dlg;
        dlg.show();
    }

    private void startUninstall(final String pkg, final String label) {
        if (mUninstalling) return;
        mUninstalling = true;
        if (mResetCountRunnable != null) {
            mHandler.removeCallbacks(mResetCountRunnable);
        }
        mCountView.setText("正在卸载「" + label + "」…");
        mCountView.invalidate();

        HostBridge.uninstallAppAsync(pkg, new HostBridge.UninstallCallback() {
            @Override
            public void onUninstallResult(final boolean ok, String targetPkg) {
                mHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        mUninstalling = false;
                        if (isFinishing() || isDestroyed()) return;
                        populateShelf(true);
                        refreshStatus();
                        mCountView.setText(ok ? "已卸载「" + label + "」" : "卸载「" + label + "」失败");
                        mCountView.invalidate();
                        mResetCountRunnable = new Runnable() {
                            @Override
                            public void run() {
                                if (!mUninstalling && !isFinishing() && !isDestroyed()) {
                                    mCountView.setText(mDefaultCountText);
                                    mCountView.invalidate();
                                }
                            }
                        };
                        mHandler.postDelayed(mResetCountRunnable, 3000L);
                    }
                });
            }
        });
    }

    private boolean launchApp(String pkg, String cls) {
        try {
            Intent i = new Intent(Intent.ACTION_MAIN);
            i.addCategory(Intent.CATEGORY_LAUNCHER);
            i.setClassName(pkg, cls);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                    | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
                    | Intent.FLAG_ACTIVITY_NO_ANIMATION);
            startActivity(i);
            overridePendingTransition(0, 0);
            HostBridge.writeForegroundPkg(pkg);
            if (WEREAD_PKG.equals(pkg)) onWeReadLaunched();
            return true;
        } catch (Throwable ignored) {
            try {
                Intent fallback = getPackageManager().getLaunchIntentForPackage(pkg);
                if (fallback != null) {
                    fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            | Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
                            | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                    startActivity(fallback);
                    overridePendingTransition(0, 0);
                    HostBridge.writeForegroundPkg(pkg);
                    if (WEREAD_PKG.equals(pkg)) onWeReadLaunched();
                    return true;
                }
            } catch (Throwable ignored2) {
            }
        }
        return false;
    }

    private void onWeReadLaunched() {
        mLaunchedWeRead = true;
        clearMemoryHintDismiss();
    }

    private boolean isMemoryHintDismissed() {
        SharedPreferences sp = getSharedPreferences(PREFS, MODE_PRIVATE);
        long deadline = sp.getLong(KEY_HINT_DISMISS_ELAPSED, 0L);
        if (deadline <= 0L) return false;
        long nowElapsed = SystemClock.elapsedRealtime();
        if (nowElapsed >= deadline) return false;
        long savedBootMs = sp.getLong(KEY_HINT_DISMISS_BOOT_MS, 0L);
        long nowBootMs = System.currentTimeMillis() - nowElapsed;
        if (savedBootMs <= 0L || Math.abs(nowBootMs - savedBootMs) > 300000L) return false;
        return true;
    }

    private void checkMemoryHint() {
        if (isMemoryHintDismissed()) {
            if (mMemHintBar != null) mMemHintBar.setVisibility(View.GONE);
            return;
        }
        final int seq = ++mHintRequestSeq;
        HostBridge.checkMemoryHintAsync(new HostBridge.MemHintCallback() {
            @Override
            public void onHint(final HostBridge.MemHint hint) {
                mHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        if (isFinishing() || isDestroyed() || !mResumed) return;
                        if (seq != mHintRequestSeq) return;
                        applyMemoryHint(hint);
                    }
                });
            }
        });
    }

    private void applyMemoryHint(HostBridge.MemHint hint) {
        if (mMemHintBar == null) return;
        if (hint == null || !hint.valid) {
            // 超时/失败时隐藏旧提示条，不让过期数值留在屏上；下次回桌面会重新检查
            mMemHintBar.setVisibility(View.GONE);
            return;
        }
        if (!hint.suggest) {
            mMemHintBar.setVisibility(View.GONE);
            return;
        }
        mHintCooldownSec = Math.max(0, hint.cooldownSec);
        if (isMemoryHintDismissed()) {
            mMemHintBar.setVisibility(View.GONE);
            return;
        }
        StringBuilder sb = new StringBuilder("内存偏紧");
        if (hint.pssMb > 0) sb.append(" · 微信读书 ").append(hint.pssMb).append("MB");
        if (hint.memAvailMb > 0) sb.append(" / 可用 ").append(hint.memAvailMb).append("MB");
        if (mBtnMemRestart != null && !mHintActionInFlight) {
            mBtnMemRestart.setText("重启微信读书");
            mBtnMemRestart.setEnabled(true);
        }
        mMemHintText.setText(sb.toString());
        mMemHintBar.setVisibility(View.VISIBLE);
    }

    private void dismissMemoryHint() {
        if (mMemHintBar != null) mMemHintBar.setVisibility(View.GONE);
        SharedPreferences.Editor ed = getSharedPreferences(PREFS, MODE_PRIVATE).edit();
        if (mHintCooldownSec > 0) {
            long nowElapsed = SystemClock.elapsedRealtime();
            long bootMs = System.currentTimeMillis() - nowElapsed;
            ed.putLong(KEY_HINT_DISMISS_ELAPSED, nowElapsed + mHintCooldownSec * 1000L);
            ed.putLong(KEY_HINT_DISMISS_BOOT_MS, bootMs);
        } else {
            ed.remove(KEY_HINT_DISMISS_ELAPSED);
            ed.remove(KEY_HINT_DISMISS_BOOT_MS);
        }
        ed.apply();
    }

    private void clearMemoryHintDismiss() {
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
                .remove(KEY_HINT_DISMISS_ELAPSED)
                .remove(KEY_HINT_DISMISS_BOOT_MS)
                .apply();
        if (mMemHintBar != null) mMemHintBar.setVisibility(View.GONE);
    }

    private void closeWeReadFromHint() {
        if (mHintActionInFlight) return;
        mHintActionInFlight = true;
        if (mBtnMemRestart != null) {
            mBtnMemRestart.setEnabled(false);
            mBtnMemRestart.setText("正在关闭…");
        }
        HostBridge.closeWeReadAsync(new HostBridge.CloseWeReadCallback() {
            @Override
            public void onResult(final boolean ok) {
                mHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        mHintActionInFlight = false;
                        if (isFinishing() || isDestroyed() || !mResumed) return;
                        if (ok) {
                            if (mMemHintBar != null) mMemHintBar.setVisibility(View.GONE);
                            showCountMessage("已关闭微信读书，下次打开将冷启动", 4000L);
                        } else {
                            if (mBtnMemRestart != null) {
                                mBtnMemRestart.setEnabled(true);
                                mBtnMemRestart.setText("重启微信读书");
                            }
                            if (mMemHintText != null) mMemHintText.setText("关闭失败，请重试");
                        }
                    }
                });
            }
        });
    }

    private void showCountMessage(String msg, long durationMs) {
        if (mCountView == null) return;
        if (mResetCountRunnable != null) mHandler.removeCallbacks(mResetCountRunnable);
        mCountView.setText(msg);
        mCountView.invalidate();
        mResetCountRunnable = new Runnable() {
            @Override
            public void run() {
                if (isFinishing() || isDestroyed()) return;
                if (!mUninstalling && mCountView != null) {
                    mCountView.setText(mDefaultCountText);
                    mCountView.invalidate();
                }
            }
        };
        mHandler.postDelayed(mResetCountRunnable, durationMs);
    }

    private void updateClock() {
        SimpleDateFormat sdf = new SimpleDateFormat("M月d日 EEEE  HH:mm", Locale.CHINA);
        mTimeView.setText(sdf.format(new Date()));
    }

    private void refreshStatus() {
        applyStatusText(HostBridge.readStatusSync());
        HostBridge.requestStatusAndRead(180L, new HostBridge.StatusCallback() {
            @Override
            public void onStatus(final HostBridge.Status st) {
                mHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        if (isFinishing() || isDestroyed()) return;
                        applyStatusText(st);
                    }
                });
            }
        });
    }

    private void applyStatusText(HostBridge.Status st) {
        if (st == null || !st.valid) return;
        StringBuilder sb = new StringBuilder();
        sb.append("Wi-Fi ").append(HostBridge.wifiLabel(st.wifi, st.wifiSsid));
        sb.append("  ·  ");
        if (st.battery >= 0) {
            sb.append(st.charging ? "充电 " : "电量 ").append(st.battery).append("%");
        } else {
            sb.append("电量 --%");
        }
        mStatusView.setText(sb.toString());
    }

    private TextView makeBottomButton(String text, boolean primary) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setGravity(Gravity.CENTER);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setTextColor(primary ? Color.WHITE : 0xFF111111);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(primary ? 0xFF111111 : Color.WHITE);
        bg.setCornerRadius(dp(8));
        bg.setStroke(dp(1.5f), 0xFF111111);
        tv.setBackground(bg);
        return tv;
    }

    private View makeDivider(int color, int heightPx) {
        View v = new View(this);
        v.setBackgroundColor(color);
        v.setLayoutParams(new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, heightPx));
        return v;
    }

    private View makeHSpacer(int widthPx) {
        View v = new View(this);
        v.setLayoutParams(new LinearLayout.LayoutParams(widthPx, 1));
        return v;
    }

    private int dp(float v) {
        return Math.max(1, Math.round(v * mDensity));
    }
}
