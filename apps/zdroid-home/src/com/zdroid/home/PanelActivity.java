package com.zdroid.home;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.text.TextUtils;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;

/**
 * Minimal high-contrast top floating control panel for KPW4 e-ink.
 * - Pure black/white segmented frontlight bar (zero anti-aliased drag smear, step 1)
 * - mLastLightEditMs guard prevents async status reads from snapping brightness back
 * - Blank-by-default crisp footer prevents overlapping text ghosting on DU updates
 */
public class PanelActivity extends Activity {
    private static final String PREFS = "zdroid_panel";
    private static final String KEY_SAVED_LIGHT = "saved_light";

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private float mDensity = 2.0f;

    private LinearLayout mCard;
    private TextView mHeaderInfo;
    private TextView mLightLabel;
    private EinkSliderView mLightBar;
    private TextView mBtnLightToggle;

    private LinearLayout mTileMode;
    private TextView mTileModeTitle;
    private TextView mTileModeSub;

    private LinearLayout mTileInvert;
    private TextView mTileInvertTitle;
    private TextView mTileInvertSub;

    private LinearLayout mTileWifi;
    private TextView mTileWifiTitle;
    private TextView mTileWifiSub;

    private TextView mBtnClean;
    private TextView mBtnKindle;
    private TextView mFeedback;

    private int mLight = 0;
    private int mLightMax = 24;
    private boolean mWifi = false;
    private String mWifiSsid = "";
    private boolean mInvert = false;
    private boolean mHdMode = false;
    private boolean mUiTilesInited = false;
    private String mUiWifiLabel;
    private boolean mUiInvert = false;
    private boolean mUiHdMode = false;
    private long mLastLightEditMs = -10000L;
    private long mLastModeEditMs = -10000L;
    private long mLastInvertEditMs = -10000L;
    private long mLastWifiEditMs = -10000L;
    private Runnable mPendingLightCmd;
    private Runnable mResetCleanRunnable;
    private Runnable mFinishRunnable;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        mDensity = getResources().getDisplayMetrics().density;
        try {
            startService(new Intent(this, PanelTriggerService.class));
        } catch (Throwable ignored) {
        }
        buildUi();
        applyStatus(HostBridge.readStatusSync());
        refreshStatus(240L);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        mLastLightEditMs = -10000L;
        mLastModeEditMs = -10000L;
        mLastInvertEditMs = -10000L;
        mLastWifiEditMs = -10000L;
        if (mFinishRunnable != null) {
            mHandler.removeCallbacks(mFinishRunnable);
            mFinishRunnable = null;
        }
        if (mBtnKindle != null) {
            mBtnKindle.setEnabled(true);
            mBtnKindle.setText("返回 Kindle");
        }
        if (mFeedback != null) {
            mFeedback.setText("");
            mFeedback.invalidate();
        }
        // 复用已有面板时不要先用磁盘旧缓存覆盖本地刚操作的状态，等异步刷新到新鲜状态再应用
        refreshStatus(220L);
    }

    @Override
    protected void onResume() {
        super.onResume();
        overridePendingTransition(0, 0);
    }

    @Override
    public void finish() {
        super.finish();
        overridePendingTransition(0, 0);
    }

    @Override
    protected void onDestroy() {
        mHandler.removeCallbacksAndMessages(null);
        mPendingLightCmd = null;
        mResetCleanRunnable = null;
        mFinishRunnable = null;
        super.onDestroy();
    }

    private void buildUi() {
        FrameLayout wrapper = new FrameLayout(this);
        wrapper.setBackgroundColor(Color.TRANSPARENT);
        wrapper.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                finish();
            }
        });

        mCard = new LinearLayout(this);
        mCard.setOrientation(LinearLayout.VERTICAL);
        mCard.setPadding(dp(16), dp(14), dp(16), dp(12));
        mCard.setClickable(true);

        GradientDrawable cardBg = new GradientDrawable();
        cardBg.setColor(Color.WHITE);
        cardBg.setCornerRadius(dp(10));
        cardBg.setStroke(dp(2), 0xFF111111);
        mCard.setBackground(cardBg);

        // --- 1. Header row: Time · Battery · Mem · Close ---
        LinearLayout hdr = new LinearLayout(this);
        hdr.setOrientation(LinearLayout.HORIZONTAL);
        hdr.setGravity(Gravity.CENTER_VERTICAL);

        mHeaderInfo = new TextView(this);
        mHeaderInfo.setText(nowTime());
        mHeaderInfo.setTextColor(Color.BLACK);
        mHeaderInfo.setBackgroundColor(Color.WHITE);
        mHeaderInfo.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        mHeaderInfo.setTypeface(Typeface.DEFAULT_BOLD);
        hdr.addView(mHeaderInfo, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        TextView closeBtn = new TextView(this);
        closeBtn.setText("×");
        closeBtn.setTextColor(Color.BLACK);
        closeBtn.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        closeBtn.setTypeface(Typeface.DEFAULT_BOLD);
        closeBtn.setGravity(Gravity.CENTER);
        closeBtn.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                finish();
            }
        });
        hdr.addView(closeBtn, new LinearLayout.LayoutParams(dp(44), dp(44)));
        mCard.addView(hdr);

        mCard.addView(makeDivider(dp(10), dp(12)));

        // --- 2. Frontlight control row (crisp segmented pure-B&W bar) ---
        LinearLayout flHdr = new LinearLayout(this);
        flHdr.setOrientation(LinearLayout.HORIZONTAL);
        flHdr.setGravity(Gravity.CENTER_VERTICAL);

        TextView flTitle = new TextView(this);
        flTitle.setText("前光亮度");
        flTitle.setTextColor(Color.BLACK);
        flTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        flTitle.setTypeface(Typeface.DEFAULT_BOLD);
        flHdr.addView(flTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.0f));

        // Fixed-width opaque white + pure black bold readout (never smears or clips)
        mLightLabel = new TextView(this);
        mLightLabel.setText("0 / 24");
        mLightLabel.setTextColor(Color.BLACK);
        mLightLabel.setBackgroundColor(Color.WHITE);
        mLightLabel.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        mLightLabel.setTypeface(Typeface.DEFAULT_BOLD);
        mLightLabel.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        mLightLabel.setSingleLine(true);
        mLightLabel.setMinHeight(dp(24));
        flHdr.addView(mLightLabel, new LinearLayout.LayoutParams(dp(120), ViewGroup.LayoutParams.WRAP_CONTENT));
        mCard.addView(flHdr);

        LinearLayout flRow = new LinearLayout(this);
        flRow.setOrientation(LinearLayout.HORIZONTAL);
        flRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams flRowLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        flRowLp.setMargins(0, dp(8), 0, dp(14));

        TextView btnMinus = makeSmallBtn("－");
        btnMinus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                setFrontlight(Math.max(0, mLight - 1), true);
            }
        });
        flRow.addView(btnMinus, new LinearLayout.LayoutParams(dp(44), dp(42)));

        mLightBar = new EinkSliderView(this, mDensity);
        mLightBar.setMax(mLightMax);
        mLightBar.setOnChangeListener(new EinkSliderView.OnChangeListener() {
            @Override
            public void onChanged(int value, boolean done) {
                setFrontlight(value, done);
            }
        });
        LinearLayout.LayoutParams sbLp = new LinearLayout.LayoutParams(0, dp(42), 1.0f);
        sbLp.setMargins(dp(8), 0, dp(8), 0);
        flRow.addView(mLightBar, sbLp);

        TextView btnPlus = makeSmallBtn("＋");
        btnPlus.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                setFrontlight(Math.min(mLightMax, mLight + 1), true);
            }
        });
        flRow.addView(btnPlus, new LinearLayout.LayoutParams(dp(44), dp(42)));

        flRow.addView(makeHSpacer(dp(8)));

        mBtnLightToggle = makeSmallBtn("关灯");
        mBtnLightToggle.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                SharedPreferences sp = getSharedPreferences(PREFS, MODE_PRIVATE);
                if (mLight > 0) {
                    sp.edit().putInt(KEY_SAVED_LIGHT, mLight).apply();
                    setFrontlight(0, true);
                } else {
                    int restore = sp.getInt(KEY_SAVED_LIGHT, Math.max(6, mLightMax / 2));
                    if (restore <= 0 || restore > mLightMax) restore = Math.max(6, mLightMax / 2);
                    setFrontlight(restore, true);
                }
            }
        });
        flRow.addView(mBtnLightToggle, new LinearLayout.LayoutParams(dp(58), dp(42)));
        mCard.addView(flRow, flRowLp);

        // --- 3. 2x2 High-frequency controls ---
        LinearLayout row1 = new LinearLayout(this);
        row1.setOrientation(LinearLayout.HORIZONTAL);

        LinearLayout tileFull = makeTile("整屏全刷", "立即清除残影");
        tileFull.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                HostBridge.sendCmdDelayed("full", 180L);
                finish();
            }
        });

        mTileMode = makeTile("清晰模式", "文字锐利 · 点切高清");
        mTileModeTitle = (TextView) mTileMode.getChildAt(0);
        mTileModeSub = (TextView) mTileMode.getChildAt(1);
        mTileMode.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                mLastModeEditMs = SystemClock.elapsedRealtime();
                mHdMode = !mHdMode;
                updateTilesUi();
                HostBridge.sendCmd(mHdMode ? "mode_hd" : "mode_clear");
                showFeedback(mHdMode ? "已切换：高清模式" : "已切换：清晰模式");
            }
        });

        LinearLayout.LayoutParams tileLp = new LinearLayout.LayoutParams(0, dp(66), 1.0f);
        row1.addView(tileFull, tileLp);
        row1.addView(makeHSpacer(dp(10)));
        row1.addView(mTileMode, tileLp);
        mCard.addView(row1);

        LinearLayout row2 = new LinearLayout(this);
        row2.setOrientation(LinearLayout.HORIZONTAL);
        LinearLayout.LayoutParams row2Lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        row2Lp.setMargins(0, dp(10), 0, dp(14));

        mTileInvert = makeTile("夜间反色", "已关闭");
        mTileInvertTitle = (TextView) mTileInvert.getChildAt(0);
        mTileInvertSub = (TextView) mTileInvert.getChildAt(1);
        mTileInvert.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                mLastInvertEditMs = SystemClock.elapsedRealtime();
                mInvert = !mInvert;
                updateTilesUi();
                HostBridge.sendCmd("invert");
                showFeedback(mInvert ? "已开启：夜间反色" : "已关闭：夜间反色");
            }
        });

        mTileWifi = makeTile("Wi-Fi", "已关闭");
        mTileWifiTitle = (TextView) mTileWifi.getChildAt(0);
        mTileWifiSub = (TextView) mTileWifi.getChildAt(1);
        mTileWifi.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                mLastWifiEditMs = SystemClock.elapsedRealtime();
                mWifi = !mWifi;
                mWifiSsid = "";
                updateTilesUi();
                HostBridge.sendCmd(mWifi ? "wifi 1" : "wifi 0");
                showFeedback(mWifi ? "已请求开启 Wi-Fi" : "已请求关闭 Wi-Fi");
                refreshStatus(3200L);
                refreshStatus(8000L);
            }
        });

        row2.addView(mTileInvert, tileLp);
        row2.addView(makeHSpacer(dp(10)));
        row2.addView(mTileWifi, tileLp);
        mCard.addView(row2, row2Lp);

        // --- 4. Bottom 3 utility actions ---
        LinearLayout row3 = new LinearLayout(this);
        row3.setOrientation(LinearLayout.HORIZONTAL);

        TextView btnHome = makeActionBtn("回桌面", false);
        btnHome.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                Intent i = new Intent(PanelActivity.this, HomeActivity.class);
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                        | Intent.FLAG_ACTIVITY_CLEAR_TOP
                        | Intent.FLAG_ACTIVITY_NO_ANIMATION);
                startActivity(i);
                finish();
            }
        });

        mBtnClean = makeActionBtn("清缓存", false);
        mBtnClean.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                if (mResetCleanRunnable != null) {
                    mHandler.removeCallbacks(mResetCleanRunnable);
                    mResetCleanRunnable = null;
                }
                mBtnClean.setEnabled(false);
                mBtnClean.setText("清理中…");
                // Keep feedback strip clean white while working so final text draws once with zero ghosting
                showFeedback("");
                HostBridge.cleanCacheAsync(new HostBridge.CleanCallback() {
                    @Override
                    public void onCleanResult(final boolean ok, final int freedMb) {
                        mHandler.post(new Runnable() {
                            @Override
                            public void run() {
                                if (isFinishing() || isDestroyed()) return;
                                mBtnClean.setEnabled(true);
                                if (ok) {
                                    mBtnClean.setText("已释 " + freedMb + "MB");
                                    showFeedback("缓存清理完成 · 已释放 " + freedMb + " MB");
                                    refreshStatus(350L);
                                    mResetCleanRunnable = new Runnable() {
                                        @Override
                                        public void run() {
                                            if (isFinishing() || isDestroyed()) return;
                                            if (mBtnClean.isEnabled()) {
                                                mBtnClean.setText("清缓存");
                                            }
                                        }
                                    };
                                    mHandler.postDelayed(mResetCleanRunnable, 2800L);
                                } else {
                                    mBtnClean.setText("清缓存");
                                    showFeedback("缓存清理超时，请重试");
                                }
                            }
                        });
                    }
                });
            }
        });

        mBtnKindle = makeActionBtn("返回 Kindle", true);
        mBtnKindle.setOnClickListener(new View.OnClickListener() {
            @Override
            public void onClick(View v) {
                mBtnKindle.setEnabled(false);
                mBtnKindle.setText("正在返回…");
                showFeedback("正在安全返回 Kindle 书架…");
                HostBridge.sendCmdWithRetry("exit", new HostBridge.SendCallback() {
                    @Override
                    public void onSent(final boolean ok) {
                        mHandler.post(new Runnable() {
                            @Override
                            public void run() {
                                if (isFinishing() || isDestroyed()) return;
                                if (ok) {
                                    if (mFinishRunnable != null) {
                                        mHandler.removeCallbacks(mFinishRunnable);
                                    }
                                    mFinishRunnable = new Runnable() {
                                        @Override
                                        public void run() {
                                            if (!isFinishing() && !isDestroyed()) {
                                                finish();
                                            }
                                        }
                                    };
                                    mHandler.postDelayed(mFinishRunnable, 250L);
                                } else {
                                    mBtnKindle.setEnabled(true);
                                    mBtnKindle.setText("返回 Kindle");
                                    showFeedback("宿主守护未响应，请重试");
                                }
                            }
                        });
                    }
                });
            }
        });

        LinearLayout.LayoutParams actLp = new LinearLayout.LayoutParams(0, dp(48), 1.0f);
        row3.addView(btnHome, actLp);
        row3.addView(makeHSpacer(dp(10)));
        row3.addView(mBtnClean, actLp);
        row3.addView(makeHSpacer(dp(10)));
        row3.addView(mBtnKindle, actLp);
        mCard.addView(row3);

        // --- 5. Fixed-height blank-by-default crisp footer (zero overlapping text, pure black 14sp bold) ---
        mCard.addView(makeDivider(dp(12), dp(8)));

        mFeedback = new TextView(this);
        mFeedback.setText("");
        mFeedback.setTextColor(Color.BLACK);
        mFeedback.setBackgroundColor(Color.WHITE);
        mFeedback.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        mFeedback.setTypeface(Typeface.DEFAULT_BOLD);
        mFeedback.setGravity(Gravity.CENTER);
        mFeedback.setSingleLine(true);
        mCard.addView(mFeedback, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(30)));

        FrameLayout.LayoutParams cardLp = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP);
        cardLp.setMargins(dp(14), dp(14), dp(14), 0);
        wrapper.addView(mCard, cardLp);

        setContentView(wrapper);
    }

    private void setFrontlight(int value, boolean immediate) {
        final int clamped = Math.max(0, Math.min(mLightMax, value));
        mLastLightEditMs = SystemClock.elapsedRealtime();
        mLight = clamped;
        updateLightUi();

        if (mPendingLightCmd != null) {
            mHandler.removeCallbacks(mPendingLightCmd);
        }
        mPendingLightCmd = new Runnable() {
            @Override
            public void run() {
                HostBridge.sendCmd("light " + clamped);
            }
        };
        if (immediate) {
            mPendingLightCmd.run();
        } else {
            mHandler.postDelayed(mPendingLightCmd, 120L);
        }
    }

    private void refreshStatus(long delayMs) {
        HostBridge.requestStatusAndRead(delayMs, new HostBridge.StatusCallback() {
            @Override
            public void onStatus(final HostBridge.Status st) {
                mHandler.post(new Runnable() {
                    @Override
                    public void run() {
                        if (isFinishing() || isDestroyed()) return;
                        applyStatus(st);
                    }
                });
            }
        });
    }

    private void applyStatus(HostBridge.Status st) {
        if (st == null || !st.valid) return;
        long now = SystemClock.elapsedRealtime();
        mLightMax = st.lightMax;
        // Never overwrite user's active edits with an older host snapshot
        if (now - mLastLightEditMs > 3000L) {
            mLight = st.light;
        }
        if (now - mLastWifiEditMs > 3000L) {
            mWifi = st.wifi;
            mWifiSsid = st.wifiSsid == null ? "" : st.wifiSsid;
        }
        if (now - mLastInvertEditMs > 3000L) {
            mInvert = st.invert;
        }
        if (now - mLastModeEditMs > 3000L) {
            mHdMode = st.hdMode;
        }

        StringBuilder hdr = new StringBuilder();
        hdr.append(nowTime());
        if (st.battery >= 0) {
            hdr.append("  ·  ").append(st.charging ? "充电 " : "电量 ").append(st.battery).append("%");
        }
        if (st.memAvailMb >= 0) {
            hdr.append("  ·  内存 ").append(st.memAvailMb).append(" MB");
        }
        mHeaderInfo.setText(hdr.toString());

        updateLightUi();
        updateTilesUi();
    }

    private void updateLightUi() {
        mLightBar.setMax(mLightMax);
        mLightBar.setProgress(mLight);
        mLightLabel.setText(mLight == 0 ? "已关闭  0/" + mLightMax : (mLight + " / " + mLightMax));
        mBtnLightToggle.setText(mLight > 0 ? "关灯" : "开灯");
    }

    private void updateTilesUi() {
        if (!mUiTilesInited || mUiHdMode != mHdMode) {
            mUiHdMode = mHdMode;
            styleTile(mTileMode, mTileModeTitle, mTileModeSub,
                    mHdMode ? "高清模式" : "清晰模式",
                    mHdMode ? "[已开启] 16级灰阶" : "文字锐利 · 点切高清",
                    mHdMode);
        }
        if (!mUiTilesInited || mUiInvert != mInvert) {
            mUiInvert = mInvert;
            styleTile(mTileInvert, mTileInvertTitle, mTileInvertSub,
                    "夜间反色",
                    mInvert ? "[已开启]" : "已关闭",
                    mInvert);
        }
        String wifiSub = HostBridge.wifiLabel(mWifi, mWifiSsid);
        if (!mUiTilesInited || !wifiSub.equals(mUiWifiLabel)) {
            mUiWifiLabel = wifiSub;
            styleTile(mTileWifi, mTileWifiTitle, mTileWifiSub,
                    "Wi-Fi",
                    wifiSub,
                    mWifi);
        }
        mUiTilesInited = true;
    }

    private void styleTile(LinearLayout box, TextView t1, TextView t2,
                           String title, String sub, boolean active) {
        // Pure paper-white background in both states avoids heavy black<->white DU ghosting on E-Ink;
        // thick 3dp solid black border + bold black indicator makes active state unmistakable.
        t1.setText(title);
        t2.setText(sub);
        t1.setTextColor(Color.BLACK);
        t2.setTextColor(active ? Color.BLACK : 0xFF222222);
        t2.setTypeface(active ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(8));
        bg.setStroke(active ? dp(3) : dp(1.5f), active ? Color.BLACK : 0xFF444444);
        box.setBackground(bg);
        t1.invalidate();
        t2.invalidate();
        box.invalidate();
    }

    private LinearLayout makeTile(String title, String sub) {
        LinearLayout box = new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER);
        box.setPadding(dp(8), dp(8), dp(8), dp(8));

        TextView t1 = new TextView(this);
        t1.setText(title);
        t1.setTextColor(Color.BLACK);
        t1.setBackgroundColor(Color.WHITE);
        t1.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        t1.setTypeface(Typeface.DEFAULT_BOLD);
        t1.setGravity(Gravity.CENTER);
        t1.setSingleLine(true);
        box.addView(t1, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        TextView t2 = new TextView(this);
        t2.setText(sub);
        t2.setTextColor(0xFF222222);
        t2.setBackgroundColor(Color.WHITE);
        t2.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        t2.setGravity(Gravity.CENTER);
        t2.setSingleLine(true);
        t2.setEllipsize(TextUtils.TruncateAt.END);
        t2.setPadding(dp(6), dp(3), dp(6), 0);
        box.addView(t2, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(8));
        bg.setStroke(dp(1.5f), 0xFF444444);
        box.setBackground(bg);
        return box;
    }

    private TextView makeSmallBtn(String text) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(Color.BLACK);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setGravity(Gravity.CENTER);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(Color.WHITE);
        bg.setCornerRadius(dp(6));
        bg.setStroke(dp(1.5f), 0xFF111111);
        tv.setBackground(bg);
        return tv;
    }

    private TextView makeActionBtn(String text, boolean primary) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(primary ? Color.WHITE : Color.BLACK);
        tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        tv.setTypeface(Typeface.DEFAULT_BOLD);
        tv.setGravity(Gravity.CENTER);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(primary ? 0xFF111111 : Color.WHITE);
        bg.setCornerRadius(dp(8));
        bg.setStroke(dp(1.5f), 0xFF111111);
        tv.setBackground(bg);
        return tv;
    }

    private void showFeedback(String msg) {
        mFeedback.setText(msg);
        mFeedback.invalidate();
    }

    private String nowTime() {
        return new SimpleDateFormat("HH:mm", Locale.CHINA).format(new Date());
    }

    private View makeDivider(int topPx, int bottomPx) {
        View v = new View(this);
        v.setBackgroundColor(0xFFCCCCCC);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        lp.setMargins(0, topPx, 0, bottomPx);
        v.setLayoutParams(lp);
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

    /**
     * Pure black-and-white discrete bar slider tailored for 300 ppi e-ink:
     * - Zero anti-aliased gray edges (sharp monochrome segments)
     * - Tap anywhere to jump directly in 1 frame; drag throttled to avoid DU smear trails
     */
    private static final class EinkSliderView extends View {
        interface OnChangeListener {
            void onChanged(int value, boolean done);
        }

        private final float mDensity;
        private final Paint mBorderPaint = new Paint();
        private final Paint mFillPaint = new Paint();
        private final Paint mBgPaint = new Paint();
        private final Paint mTickWhite = new Paint();
        private final Paint mTickBlack = new Paint();
        private int mMax = 24;
        private int mProgress = 0;
        private long mLastMoveRedrawMs = 0L;
        private OnChangeListener mListener;

        EinkSliderView(Context ctx, float density) {
            super(ctx);
            mDensity = density;
            mBorderPaint.setColor(Color.BLACK);
            mBorderPaint.setStyle(Paint.Style.STROKE);
            mBorderPaint.setStrokeWidth(Math.max(2f, 1.5f * density));
            mFillPaint.setColor(Color.BLACK);
            mFillPaint.setStyle(Paint.Style.FILL);
            mBgPaint.setColor(Color.WHITE);
            mBgPaint.setStyle(Paint.Style.FILL);
            mTickWhite.setColor(Color.WHITE);
            mTickWhite.setStrokeWidth(Math.max(1f, 1.0f * density));
            mTickBlack.setColor(0xFF555555);
            mTickBlack.setStrokeWidth(Math.max(1f, 1.0f * density));
        }

        void setMax(int max) {
            int nm = Math.max(1, max);
            if (nm != mMax) {
                mMax = nm;
                if (mProgress > mMax) {
                    mProgress = mMax;
                }
                invalidate();
            }
        }

        void setProgress(int p) {
            int np = Math.max(0, Math.min(mMax, p));
            if (np != mProgress) {
                mProgress = np;
                invalidate();
            }
        }

        void setOnChangeListener(OnChangeListener l) {
            mListener = l;
        }

        @Override
        protected void onDraw(Canvas c) {
            float w = getWidth();
            float h = getHeight();
            float barH = Math.min(h - 6f * mDensity, 18f * mDensity);
            float top = (h - barH) * 0.5f;
            float bot = top + barH;
            float left = 2f * mDensity;
            float right = w - 2f * mDensity;
            float usable = Math.max(1f, right - left);
            float fillR = left + usable * ((float) mProgress / (float) mMax);

            // Solid pure white background + solid pure black progress fill (no gray gradients)
            c.drawRect(left, top, right, bot, mBgPaint);
            if (mProgress > 0) {
                c.drawRect(left, top, fillR, bot, mFillPaint);
            }
            // Crisp 6-segment ruler ticks (every 4 levels on 0..24)
            int segs = 6;
            for (int i = 1; i < segs; i++) {
                float tx = left + usable * ((float) i / (float) segs);
                c.drawLine(tx, top + 2f, tx, bot - 2f, (tx <= fillR) ? mTickWhite : mTickBlack);
            }
            c.drawRect(left, top, right, bot, mBorderPaint);
        }

        @Override
        public boolean onTouchEvent(MotionEvent ev) {
            int act = ev.getActionMasked();
            if (act == MotionEvent.ACTION_CANCEL) {
                // Never commit cancel coordinates (often 0,0 -> pitch black frontlight); flush current level
                if (mListener != null) {
                    mListener.onChanged(mProgress, true);
                }
                return true;
            }
            if (act == MotionEvent.ACTION_DOWN || act == MotionEvent.ACTION_MOVE
                    || act == MotionEvent.ACTION_UP) {
                float left = 2f * mDensity;
                float usable = Math.max(1f, getWidth() - left * 2f);
                float ratio = (ev.getX() - left) / usable;
                if (ratio < 0f) ratio = 0f;
                if (ratio > 1f) ratio = 1f;
                int val = Math.round(ratio * mMax);
                boolean done = (act == MotionEvent.ACTION_UP);
                long now = SystemClock.elapsedRealtime();
                // On drag, throttle visual redraws to avoid DU ghosting smear; always commit on DOWN/UP
                if (act == MotionEvent.ACTION_MOVE && (Math.abs(val - mProgress) < 2 || now - mLastMoveRedrawMs < 150L)) {
                    return true;
                }
                if (val != mProgress || done) {
                    mLastMoveRedrawMs = now;
                    mProgress = val;
                    invalidate();
                    if (mListener != null) {
                        mListener.onChanged(val, done);
                    }
                }
                return true;
            }
            return super.onTouchEvent(ev);
        }
    }
}
