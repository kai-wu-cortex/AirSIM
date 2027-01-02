package com.airsim.phonecontrol;

import com.airsim.phonecontrol.voble.VoBLEGatewayService;
import android.Manifest;
import android.app.Activity;
import android.app.role.RoleManager;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CountDownTimer;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.telecom.TelecomManager;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONObject;
import org.json.JSONArray;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {
    private static final int ROLE_REQUEST = 100;
    private static final int DEFAULT_APPS_REQUEST = 102;
    private static final int OPTIONAL_SMS_REQUEST = 103;
    private static final int CALL_ACCOUNT_PERMISSION_REQUEST = 104;
    private static final int SHIZUKU_SETUP_REQUEST = 105;
    private static final int DIAGNOSTIC_TXT_REQUEST = 106;
    private static final int NEARBY_PERMISSION_REQUEST = 107;
    private static final java.util.concurrent.ExecutorService DIAGNOSTIC_WORKER = Executors.newSingleThreadExecutor();
    private static final String SHIZUKU_STARTUP_CHECKED = "shizuku_startup_checked";
    private static final String OPTIONAL_SMS_PROMPTED = "optional_sms_prompted";
    private static final java.util.concurrent.ExecutorService SMS_SCAN_WORKER =
            Executors.newSingleThreadExecutor();

    private int BG = Color.rgb(8, 14, 20);
    private int SURFACE = Color.rgb(17, 28, 39);
    private int SURFACE_HIGH = Color.rgb(23, 36, 49);
    private int BORDER = Color.rgb(42, 58, 73);
    private int PRIMARY = Color.rgb(52, 229, 170);
    private int CYAN = Color.rgb(73, 231, 224);
    private int BLUE = Color.rgb(47, 128, 237);
    private int TEXT = Color.rgb(244, 247, 250);
    private int MUTED = Color.rgb(166, 179, 193);
    private int WARNING = Color.rgb(255, 184, 77);
    private int DANGER = Color.rgb(255, 99, 99);

    private enum Page { STATUS, CALLS, MESSAGES, DEBUG, SETTINGS }
    private LocalPhonePanel localPhonePanel;
    private String localDialDraft = "";
    private StandaloneDashboard dashboard;
    private PhoneSettings phoneSettings;
    private PhoneSettings.Group settingsGroup;
    private CallFlowPanel callFlow;
    private boolean debugTools;
    private boolean cloudStatusRead;
    private boolean customRelay;
    private int pairedPhones;
    private boolean storedBluetooth;
    private long pairingCheckedAt;
    private final Runnable flowTick = new Runnable() {
        @Override public void run() {
            if (!resumed || callFlow == null) return;
            callFlow.render();
            handler.postDelayed(this, 1_000);
        }
    };
    private enum Feature { VOWLAN, AGENT, PCM, PUSH, SHIZUKU }

    private FrameLayout contentHost;
    private LinearLayout bottomBar;
    private final List<TextView> navigationItems = new ArrayList<>();
    private Page currentPage = Page.STATUS;
    private HealthTile pcmHealthTile;
    private HealthTile privilegeHealthTile;
    private TextView audioCompatibilityTitle;
    private TextView audioCompatibilityDetails;
    private final TextView[] flowHeadings = new TextView[9];
    private TextView flowEvidence, flowCurrent, flowPrevious, flowRefresh;
    private LinearLayout flowGrid;
    private boolean showPreviousFlow;
    private int selectedFlowNode = -1;
    private long renderedFlowSequence = -1;

    private LiveStatusPoller pcmStatusPoller;
    private boolean resumed;
    private AppUpdatePresenter appUpdates;

    private EditText endpoint;
    private EditText token;
    private EditText number;
    private String selectedMode;
    private TextView status;
    private TextView shizukuStatus;
    private RadioGroup privilegeChannelGroup;
    private final java.util.Map<Integer, PrivilegeChannelPreference.Channel> privilegeChannelIDs
            = new java.util.LinkedHashMap<>();
    private boolean updatingPrivilegeChannel;
	private TextView installerStatus;
    private TextView pairingStatus;
    private TextView pairingCodeView;
    private TextView pairingCountdownView;
    private TextView voBLEAuthenticationStatusView;
    private TextView voBLEPairingCodeView;
    private TextView voBLEDiagnosticsView;
    private TextView voBLEClearCredentialButton;
    private boolean voBLEAuthenticationVisible;
    private LinearLayout debugRows;
    private String lastRenderedDebugLog;
    private String lastRenderedDebugFilter;
    private TextView agentRefreshResult;
    private String agentRefreshMessage = "点击刷新以查看 Agent 的实际返回结果";
    private int agentRefreshColor = MUTED;
    private int agentRefreshGeneration;
    private String activeDebugFilter = "全部";
    private boolean realtimeLogging = true;
    private boolean agentOnline;
    private String agentDetail = "待检测";
    private boolean pushConfigured;
    private TextView cloudSMSStatus;
    private String pushDetail = "尚未检查";
    private String pushDiagnostic = "尚未读取 Agent 的 Push 状态";
	private boolean cloudEnabled;
	private boolean cloudRelayConfigured;
	private String cloudLastError = "";
	private boolean avfStartupPromptShown;
	private boolean crashPromptShown;
    private ShizukuStartupPolicy shizukuStartupPolicy;
    private boolean startupSetupPending;
    private boolean startupSetupInFlight;
    private boolean startupSetupCompleted;
    private AlertDialog shizukuStartupDialog;
    private final Runnable startupSetup = () -> {
        if (startupSetupPending) continueStartupSetup();
    };

    private PairingServer pairingServer;
    private CountDownTimer pairingCountdown;
    private long pairingGeneration;
    private NearbyPairingAdvertiser nearbyAdvertiser;
    private AlertDialog nearbyDialog;
    private LinearLayout nearbyCard;
    private TextView nearbyStatus;
    private TextView nearbyPermission;
    private long pairingExpiresAt;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable debugRefresh = new Runnable() {
        @Override public void run() {
            if (resumed && currentPage == Page.DEBUG && debugRows != null && realtimeLogging) {
                refreshDebugLog();
                handler.postDelayed(this, 2_000);
            }
        }
    };
    private final Runnable voBLEAuthenticationRefresh = new Runnable() {
        @Override public void run() {
            if (!voBLEAuthenticationVisible) return;
            renderVoBLEAuthenticationStatus();
            handler.postDelayed(this, 500);
        }
    };

    @Override protected void onCreate(Bundle state) {
        if (RuntimeMode.isStandalone(this)) {
            LocalPhoneUI.theme(this);
            BG = LocalPhoneUI.bg(this); SURFACE = LocalPhoneUI.surface(this);
            SURFACE_HIGH = LocalPhoneUI.raised(this); BORDER = LocalPhoneUI.outline(this);
            PRIMARY = LocalPhoneUI.accent(this); CYAN = PRIMARY; BLUE = PRIMARY;
            TEXT = LocalPhoneUI.textColor(this); MUTED = LocalPhoneUI.muted(this);
            WARNING = LocalPhoneUI.warning(this);
            agentRefreshColor = MUTED;
            DANGER = LocalPhoneUI.error(this);
        }
        super.onCreate(state);
        appUpdates = new AppUpdatePresenter(this, () -> resumed && startupSetupCompleted
                && !startupSetupPending && !startupSetupInFlight && CallRepository.firstId().isEmpty());
        shizukuStartupPolicy = new ShizukuStartupPolicy(
                state != null && state.getBoolean(SHIZUKU_STARTUP_CHECKED, false));
        pcmStatusPoller = new LiveStatusPoller(() -> {
            ShizukuBridgeManager bridge = ShizukuBridgeManager.get(this);
            bridge.refreshBridgeStatus();
            renderAudioCompatibility();
            refreshPrivilegeTile();
            refreshCloudSMSStatus();
            refreshOverview();
            if (currentPage == Page.SETTINGS) refreshShizukuStatus();
            return bridge.bridgeRunning();
        }, this::renderPCMStatus, new LiveStatusPoller.Scheduler() {
            @Override public void postDelayed(Runnable task, long delayMillis) {
                handler.postDelayed(task, delayMillis);
            }
            @Override public void removeCallbacks(Runnable task) {
                handler.removeCallbacks(task);
            }
        }, 1_000);
        configureWindow();
        setContentView(buildShell());
        if (state != null) localDialDraft = state.getString("local_dial_draft", "");
        Page restorePage = Page.STATUS;
        if (state != null && RuntimeMode.isStandalone(this)) {
            try {
                restorePage = Page.valueOf(state.getString("local_page", "STATUS"));
                if (restorePage == Page.DEBUG) debugTools = state.getBoolean("debug_tools");
                if (restorePage == Page.SETTINGS && state.containsKey("settings_group"))
                    settingsGroup = PhoneSettings.Group.valueOf(state.getString("settings_group"));
            } catch (IllegalArgumentException ignored) { }
        }
        showPage(restorePage);
        handleLocalIntent(getIntent());
        refreshStatus();
        refreshAgent();
		String[] missingPermissions = RuntimePermissionPolicy.missingPermissions(
				Build.VERSION.SDK_INT,
				checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS) == PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
						== PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
						== PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE)
						== PackageManager.PERMISSION_GRANTED);
		if (missingPermissions.length > 0 && !localPhonePage()) {
            requestPermissions(missingPermissions, 101);
		} else if(!localPhonePage()) {
			requestOptionalSMSPermission();
		} else {startupSetupPending=true;}
    }

	@Override public void onRequestPermissionsResult(
			int requestCode, String[] permissions, int[] grantResults) {
		super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == NEARBY_PERMISSION_REQUEST) {
            refreshNearbyPairing();
            return;
        }
        if (requestCode == LocalPhonePanel.READ_PERMISSION && localPhonePanel != null) localPhonePanel.refreshAccess();
		if (requestCode == 101 && !localPhonePage()) requestOptionalSMSPermission();
		if (requestCode == 101 && hasVoBLEPermissions()) {
			com.airsim.phonecontrol.voble.VoBLEGatewayService.start(this);
		}
		if (requestCode == OPTIONAL_SMS_REQUEST) {
			startSMSInboxBaselineIfAuthorized();
			continueStartupSetup();
			if (currentPage == Page.SETTINGS) showPage(Page.SETTINGS);
		}
		if (requestCode == CALL_ACCOUNT_PERMISSION_REQUEST && currentPage == Page.SETTINGS) {
			showPage(Page.SETTINGS);
		}
	}

	private void requestOptionalSMSPermission() {
		boolean granted = checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED;
		boolean prompted = getPreferences(MODE_PRIVATE).getBoolean(OPTIONAL_SMS_PROMPTED, false);
		String[] missing = RuntimePermissionPolicy.optionalInboxPermissions(granted, prompted);
		if (missing.length == 0) {
			continueStartupSetup();
			return;
		}
		getPreferences(MODE_PRIVATE).edit().putBoolean(OPTIONAL_SMS_PROMPTED, true).apply();
		requestPermissions(missing, OPTIONAL_SMS_REQUEST);
	}

	private boolean hasVoBLEPermissions() {
		return Build.VERSION.SDK_INT < 31
				|| (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
				&& checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED);
	}

	private void startSMSInboxBaselineIfAuthorized() {
		if (checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED) {
			SMS_SCAN_WORKER.execute(() -> SMSInboxScanner.scanIfDue(getApplicationContext()));
		}
	}

    private void configureWindow() {
        getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(0);
        if (RuntimeMode.isStandalone(this)) LocalPhoneUI.window(this);
    }

    private View buildShell() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);
        root.setFitsSystemWindows(false);

        contentHost = new FrameLayout(this);
        root.addView(contentHost, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        bottomBar = buildBottomBar();
        root.addView(bottomBar, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, RuntimeMode.isStandalone(this) ? ViewGroup.LayoutParams.WRAP_CONTENT : dp(78)));

        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                if (RuntimeMode.isStandalone(this)) {
                    view.setPadding(bars.left, bars.top, bars.right, ime.bottom > bars.bottom ? ime.bottom : 0);
                    bottomBar.setPadding(dp(4), dp(8), dp(4), dp(6) + (ime.bottom > bars.bottom ? 0 : bars.bottom));
                } else view.setPadding(bars.left, bars.top, bars.right, Math.max(bars.bottom, ime.bottom));
                View focused = getCurrentFocus();
                if (focused instanceof EditText && ime.bottom > 0) focused.post(() ->
                        focused.requestRectangleOnScreen(new android.graphics.Rect(0, 0,
                                focused.getWidth(), focused.getHeight()), false));
            } else {
                view.setPadding(0, insets.getSystemWindowInsetTop(), 0,
                        insets.getSystemWindowInsetBottom());
            }
            return RuntimeMode.isStandalone(this) ? (Build.VERSION.SDK_INT >= 30 ? WindowInsets.CONSUMED : insets.consumeSystemWindowInsets()) : insets;
        });
        return root;
    }

    private LinearLayout buildBottomBar() {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER);
        bar.setPadding(dp(10), dp(6), dp(10), dp(8));
        if (RuntimeMode.isStandalone(this)) bar.setBackgroundColor(LocalPhoneUI.navigation(this));
        else bar.setBackground(rounded(SURFACE, 28, BORDER, 1));
        navigationItems.clear();
        bar.addView(navigationItem("状态", android.R.drawable.presence_online, Page.STATUS), weighted());
        bar.addView(navigationItem("通话", android.R.drawable.sym_action_call, Page.CALLS), weighted());
        if (RuntimeMode.isStandalone(this)) bar.addView(navigationItem("短信", android.R.drawable.ic_dialog_email, Page.MESSAGES), weighted());
        bar.addView(navigationItem("调试", android.R.drawable.ic_menu_info_details, Page.DEBUG), weighted());
        bar.addView(navigationItem("设置", android.R.drawable.ic_menu_preferences, Page.SETTINGS), weighted());
        return bar;
    }

    private TextView navigationItem(String title, int icon, Page page) {
        TextView item = label(title, 12, MUTED, Gravity.CENTER);
        item.setCompoundDrawablesWithIntrinsicBounds(0, icon, 0, 0);
        item.setCompoundDrawableTintList(ColorStateList.valueOf(MUTED));
        item.setCompoundDrawablePadding(dp(3));
        item.setPadding(dp(4), dp(4), dp(4), dp(4));
        if (RuntimeMode.isStandalone(this)) {
            item.setMinHeight(dp(54));
            item.setPadding(dp(2), 0, dp(2), 0);
            item.setFocusable(true);
            item.setBackground(LocalPhoneUI.ripple(this, Color.TRANSPARENT, 20));
            item.setContentDescription(title);
        }
        item.setOnClickListener(ignored -> {
            if (page == Page.SETTINGS) settingsGroup = null;
            if (page == Page.DEBUG) debugTools = false;
            showPage(page);
        });
        item.setTag(page);
        navigationItems.add(item);
        return item;
    }

    private void showPage(Page page) {
        if (pairingServer != null) stopPairingServer();
        if (RuntimeMode.isStandalone(this) && currentPage == Page.CALLS && number != null) localDialDraft = number.getText().toString();
        if (localPhonePanel != null) { localPhonePanel.close(); localPhonePanel = null; }
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        if (callFlow != null) callFlow.close();
        handler.removeCallbacks(flowTick);
        callFlow = null;
        dashboard = null;
        phoneSettings = null;
        agentRefreshResult = null;
        debugRows = null;
        if (page != Page.SETTINGS) settingsGroup = null;
        if (page != Page.DEBUG) debugTools = false;
        voBLEAuthenticationVisible = false;
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        voBLEAuthenticationStatusView = null;
        voBLEPairingCodeView = null;
        voBLEDiagnosticsView = null;
        voBLEClearCredentialButton = null;
        pcmHealthTile = null;
        privilegeHealthTile = null;
        cloudSMSStatus = null;
        shizukuStatus = null;
        privilegeChannelGroup = null;
        audioCompatibilityTitle = null;
        audioCompatibilityDetails = null;
        currentPage = page;
        handler.removeCallbacks(debugRefresh);
        bottomBar.setVisibility(View.VISIBLE);
        contentHost.removeAllViews();
        View content;
        switch (page) {
        case CALLS: content = callsPage(); break;
        case MESSAGES:
            localPhonePanel = new LocalPhonePanel(this, true);
            content = localPhonePanel.messages(); break;
        case DEBUG: content = debugPage(); break;
        case SETTINGS: content = settingsPage(); break;
        case STATUS:
        default: content = statusPage(); break;
        }
        contentHost.addView(content, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        updateNavigation();
        if (localPhonePanel != null && resumed) localPhonePanel.resume();
        if (resumed && callFlow != null) handler.post(flowTick);
        if (resumed && page == Page.DEBUG && realtimeLogging && debugRows != null) handler.post(debugRefresh);
        if ((page == Page.STATUS || page == Page.SETTINGS) && resumed) {pcmStatusPoller.start();if(startupSetupPending) scheduleStartupSetup();}
    }

    private void updateNavigation() {
        for (TextView item : navigationItems) {
            boolean selected = item.getTag() == currentPage;
            int color = selected ? PRIMARY : MUTED;
            item.setTextColor(color);
            item.setTypeface(Typeface.DEFAULT, selected ? Typeface.BOLD : Typeface.NORMAL);
            item.setCompoundDrawableTintList(ColorStateList.valueOf(color));
            item.setSelected(selected);
            if (RuntimeMode.isStandalone(this)) {
                item.setCompoundDrawableTintList(null);
                String symbol = switch ((Page)item.getTag()) {
                    case STATUS -> "status"; case CALLS -> "call"; case MESSAGES -> "sms";
                    case DEBUG -> "debug"; case SETTINGS -> "settings";
                };
                item.setCompoundDrawables(null, LocalPhoneUI.navigationIcon(this, symbol, selected), null, null);
                item.setTextColor(selected ? TEXT : MUTED);
            }
        }
    }

    private void setAlertMode(String mode) {
        AppConfig.setMode(this, mode);
        selectedMode = mode;
    }

    private void openHomeLink(StandaloneDashboard.Link link) {
        switch (link) {
            case PAIR -> openPairingPage();
            case LAN -> showFeatureDetails(Feature.VOWLAN);
            case CALL -> {
                if (dialerRoleHeld() && granted(Manifest.permission.CALL_PHONE)) showPage(Page.CALLS);
                else openSettings(PhoneSettings.Group.ROLES);
            }
            case SMS -> showPage(Page.MESSAGES);
            case BLUETOOTH -> openVoBLEAuthenticationPage();
            case RELAY -> showFeatureDetails(Feature.PUSH);
            case AUDIO -> showFeatureDetails(Feature.PCM);
            case PRIVILEGE -> showFeatureDetails(Feature.SHIZUKU);
            case FLOW -> showPage(Page.DEBUG);
            case AGENT -> showFeatureDetails(Feature.AGENT);
            case LOGS -> openDebugTools(true);
        }
    }

    private boolean granted(String permission) {
        return checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    private void readPairingSummary() {
        // Pairing credentials are stable between page changes. The live poll only needs counts.
        pairedPhones = VoWLANPairingStore.records(this).size();
        storedBluetooth = VoBLEGatewayService.hasStoredCredential(this);
        pairingCheckedAt = android.os.SystemClock.elapsedRealtime();
    }

    private void refreshOverview() {
        if ((dashboard == null && phoneSettings == null) || bottomBar.getVisibility() != View.VISIBLE) return;
        if (android.os.SystemClock.elapsedRealtime() - pairingCheckedAt >= 10_000) readPairingSummary();
        boolean bleActive = VoBLEGatewayService.isAuthenticated();
        String privilege = privilegeReady() ? ShizukuBridgeManager.get(this).activePrivilegeLabel() : "";
        boolean error = !cloudLastError.isBlank() && (cloudEnabled || !cloudStatusRead);
        String relay = HostStatusPresentation.relay(cloudStatusRead, cloudEnabled, cloudRelayConfigured, error, customRelay);
        if (phoneSettings != null) phoneSettings.bind(pairedPhones, bleActive, storedBluetooth, relay, privilege);
        if (dashboard != null) {
            boolean dialer = dialerRoleHeld();
            dashboard.bind(new StandaloneDashboard.State(pairedPhones, vowlanReady(dialer, pairedPhones > 0),
                    bleActive, storedBluetooth, cloudRelayConfigured, relay, error, privilege, pcmBridgeRunning(), dialer,
                    granted(Manifest.permission.CALL_PHONE), granted(Manifest.permission.RECEIVE_SMS),
                    granted(Manifest.permission.SEND_SMS), agentOnline, agentDetail,
                    CallFlowPresentation.latest(CallDiagnostics.snapshots())));
        }
    }

    private View standaloneStatus() {
        readPairingSummary();
        dashboard = new StandaloneDashboard(this, latestActivity(), this::openHomeLink, this::setAlertMode);
        cloudSMSStatus = dashboard.cloudSMS;
        refreshCloudSMSStatus();
        refreshOverview();
        CallDiagnostics.load(this, () -> { if (!isDestroyed() && dashboard != null) refreshOverview(); });
        return scroll(dashboard.body);
    }

    private void openDebugTools(boolean visible) {
        debugTools = visible;
        showPage(Page.DEBUG);
    }

    private void openSettings(PhoneSettings.Group group) {
        settingsGroup = group;
        showPage(Page.SETTINGS);
    }

    private void addDeviceSettings(LinearLayout root) {
        boolean paired = VoWLANPairingStore.configured(this);
        PhoneComponents.section(root, "本机连接状态");
        boolean ready = vowlanReady();
        root.addView(label(MainScreenPresentation.connectionModeTitle(
                ready, cloudEnabled, cloudRelayConfigured, cloudLastError), 16, TEXT, Gravity.START), matchWithTop(8));
        root.addView(description(MainScreenPresentation.connectionModeDetail(
                ready, cloudEnabled, cloudRelayConfigured, cloudLastError)), matchWithTop(6));
        PhoneComponents.entry(root, "wifi", "VoWLAN", paired ? "已配对" : "未配对",
                () -> showFeatureDetails(Feature.VOWLAN));
        root.addView(description(vowlanNetworkLine()));
        PhoneComponents.entry(root, "bluetooth", "蓝牙 VoBLE", "认证管理", this::openVoBLEAuthenticationPage);
        root.addView(description(VoBLEGatewayService.diagnosticsSummary()));
        PhoneComponents.entry(root, "cloud", "云端 Relay", "连接详情", () -> showFeatureDetails(Feature.PUSH));
        TextView pair = primaryButton(paired ? "配对其他 iPhone" : "配对 iPhone", PRIMARY);
        pair.setOnClickListener(v -> openPairingPage());
        root.addView(pair, matchWithTop(16));
    }

    private View statusPage() {
        if (RuntimeMode.isStandalone(this)) return standaloneStatus();
        LinearLayout root = pageRoot();
        root.addView(pageTitle("AirSIM Bridge", "运行中"));

        boolean paired = VoWLANPairingStore.configured(this);
        LinearLayout hero = card(SURFACE_HIGH, 24);
        hero.setOrientation(LinearLayout.HORIZONTAL);
        hero.setGravity(Gravity.CENTER_VERTICAL);
        hero.setPadding(dp(18), dp(20), dp(18), dp(20));
        ImageView wifi = icon(android.R.drawable.ic_menu_share, CYAN, 54);
        wifi.setBackground(rounded(Color.rgb(20, 80, 73), 28, Color.TRANSPARENT, 0));
        wifi.setPadding(dp(14), dp(14), dp(14), dp(14));
        hero.addView(wifi, new LinearLayout.LayoutParams(dp(58), dp(58)));
        LinearLayout heroCopy = column(dp(14));
        boolean localReady = vowlanReady();
        TextView heroTitle = label(
                paired ? (localReady ? "VoWLAN 已就绪" : "VoWLAN 准备中") : "VoWLAN 尚未配对",
                25, localReady ? CYAN : WARNING, Gravity.START);
        heroTitle.setTypeface(Typeface.DEFAULT_BOLD);
        heroCopy.addView(heroTitle);
        heroCopy.addView(label(vowlanNetworkLine(), 14, MUTED, Gravity.START));
        hero.addView(heroCopy, weighted());
        hero.setClickable(true);
        hero.setOnClickListener(ignored -> showFeatureDetails(Feature.VOWLAN));
        root.addView(hero, matchWithTop(16));

        String connectionMode = MainScreenPresentation.connectionModeTitle(
                localReady, cloudEnabled, cloudRelayConfigured, cloudLastError);
        String connectionDetail = MainScreenPresentation.connectionModeDetail(
                localReady, cloudEnabled, cloudRelayConfigured, cloudLastError);
        boolean relayWarning = cloudEnabled && (!cloudRelayConfigured || !cloudLastError.isBlank());
        int connectionColor = relayWarning ? WARNING : localReady ? CYAN : cloudEnabled ? BLUE : WARNING;
        LinearLayout connectionCard = card(SURFACE, 18);
        connectionCard.setOrientation(LinearLayout.VERTICAL);
        connectionCard.setPadding(dp(16), dp(14), dp(16), dp(14));
        connectionCard.addView(overline("本机连接状态"));
        TextView connectionTitle = label(connectionMode, 18, connectionColor, Gravity.START);
        connectionTitle.setTypeface(Typeface.DEFAULT_BOLD);
        connectionCard.addView(connectionTitle, matchWithTop(5));
        connectionCard.addView(label(connectionDetail, 13, MUTED, Gravity.START), matchWithTop(5));
        root.addView(connectionCard, matchWithTop(12));

        LinearLayout bluetoothCard = card(SURFACE, 18);
        bluetoothCard.setOrientation(LinearLayout.VERTICAL);
        bluetoothCard.setPadding(dp(16), dp(14), dp(16), dp(14));
        bluetoothCard.addView(overline("蓝牙通话（诊断已脱敏）"));
        bluetoothCard.addView(label(
                com.airsim.phonecontrol.voble.VoBLEGatewayService.diagnosticsSummary(),
                14, MUTED, Gravity.START), matchWithTop(5));
        root.addView(bluetoothCard, matchWithTop(10));

        LinearLayout firstHealthRow = row();
        HealthTile agentTile = healthTile(
                RuntimeMode.agentLabel(this), agentOnline ? "在线" : agentDetail,
                android.R.drawable.ic_menu_manage, agentOnline);
        agentTile.view.setOnClickListener(ignored -> showFeatureDetails(Feature.AGENT));
        firstHealthRow.addView(agentTile.view, weightedWithEnd(5));
        pcmHealthTile = healthTile(
                "PCM 音频桥", pcmBridgeRunning() ? "进程运行" : "待启动",
                android.R.drawable.ic_media_play, pcmBridgeRunning());
        pcmHealthTile.view.setOnClickListener(ignored -> showFeatureDetails(Feature.PCM));
        firstHealthRow.addView(pcmHealthTile.view, weightedWithStart(5));
        root.addView(firstHealthRow, matchWithTop(12));

        LinearLayout secondHealthRow = row();
        HealthTile pushTile = healthTile(
                "Push / Relay", pushDetail,
                android.R.drawable.stat_notify_sync, pushConfigured);
        pushTile.view.setOnClickListener(ignored -> showFeatureDetails(Feature.PUSH));
        secondHealthRow.addView(pushTile.view, weightedWithEnd(5));
        HealthTile shizukuTile = healthTile(
                "权限通道", privilegeReady() ? ShizukuBridgeManager.get(this).activePrivilegeLabel() + " 已连接" : "待连接",
                android.R.drawable.ic_lock_idle_lock, privilegeReady());
        privilegeHealthTile = shizukuTile;
        shizukuTile.view.setOnClickListener(ignored -> showFeatureDetails(Feature.SHIZUKU));
        secondHealthRow.addView(shizukuTile.view, weightedWithStart(5));
        root.addView(secondHealthRow, matchWithTop(10));

        root.addView(audioCompatibilityCard(), matchWithTop(12));

        root.addView(modeSelector(), matchWithTop(14));

        TextView pairing = primaryButton(paired ? "重新配对 iPhone" : "配对新 iPhone", BLUE);
        pairing.setCompoundDrawablesWithIntrinsicBounds(android.R.drawable.ic_input_add, 0, 0, 0);
        pairing.setCompoundDrawableTintList(ColorStateList.valueOf(RuntimeMode.isStandalone(this) ? LocalPhoneUI.onAccent(this) : Color.WHITE));
        pairing.setCompoundDrawablePadding(dp(8));
        pairing.setOnClickListener(ignored -> openPairingPage());
        root.addView(pairing, matchWithTop(14));

        root.addView(sectionTitle("最近活动"), matchWithTop(22));
        LinearLayout recent = card(SURFACE, 18);
        recent.setPadding(dp(16), dp(14), dp(16), dp(14));
        recent.setOrientation(LinearLayout.HORIZONTAL);
        recent.setGravity(Gravity.CENTER_VERTICAL);
        View dot = new View(this);
        dot.setBackground(rounded(PRIMARY, 7, Color.TRANSPARENT, 0));
        recent.addView(dot, new LinearLayout.LayoutParams(dp(10), dp(10)));
        TextView activity = label(latestActivity(), 14, TEXT, Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams activityParams = weighted();
        activityParams.leftMargin = dp(12);
        recent.addView(activity, activityParams);
        recent.setOnClickListener(ignored -> showPage(Page.DEBUG));
        root.addView(recent, matchWithTop(10));

        status = label("", 12, MUTED, Gravity.START);
        status.setVisibility(View.GONE);
        root.addView(status);
        return scroll(root);
    }

    private View callsPage() {
        if (RuntimeMode.isStandalone(this)) {
            number = LocalPhoneUI.input(this, "输入电话号码", InputType.TYPE_CLASS_PHONE);
            number.setId(17100); number.setText(localDialDraft); number.setSelection(number.length());
            localPhonePanel = new LocalPhonePanel(this, false);
            return localPhonePanel.calls(number, this::placeSystemCall, this::chooseDefaultCallAccount, this::requestDialerRole);
        }
        LinearLayout root = pageRoot();
        root.addView(pageTitle("通话控制", null));
        root.addView(description("三星 Telecom 本机控制；iPhone 通话优先使用 VoWLAN，局域网不可用时由云端中继。"), matchWithTop(8));

        LinearLayout dialCard = card(SURFACE, 24);
        dialCard.setOrientation(LinearLayout.VERTICAL);
        dialCard.setPadding(dp(18), dp(18), dp(18), dp(18));
        dialCard.addView(overline("拨号号码"));
        number = input("输入电话号码", InputType.TYPE_CLASS_PHONE);
        dialCard.addView(number, matchWithTop(8));
        TextView call = primaryButton("通过系统 Telecom 拨号", PRIMARY);
        call.setTextColor(BG);
        call.setOnClickListener(ignored -> placeSystemCall());
        dialCard.addView(call, matchWithTop(14));
        root.addView(dialCard, matchWithTop(18));

        root.addView(sectionTitle("当前通话"), matchWithTop(22));
        LinearLayout actions = row();
        TextView answer = secondaryButton("三星接听");
        answer.setOnClickListener(ignored -> localCall("answer"));
        TextView hangup = secondaryButton("挂断通话");
        hangup.setTextColor(DANGER);
        hangup.setOnClickListener(ignored -> localCall("end"));
        actions.addView(answer, weightedWithEnd(5));
        actions.addView(hangup, weightedWithStart(5));
        root.addView(actions, matchWithTop(10));

        LinearLayout roleCard = card(SURFACE, 20);
        roleCard.setOrientation(LinearLayout.VERTICAL);
        roleCard.setPadding(dp(16), dp(14), dp(16), dp(14));
        roleCard.addView(label(roleText(), 15, TEXT, Gravity.START));
        roleCard.addView(description("紧急呼叫始终由系统预装拨号器处理。"), matchWithTop(4));
        roleCard.setOnClickListener(ignored -> requestDialerRole());
        root.addView(roleCard, matchWithTop(18));
        return scroll(root);
    }

    private View debugPage() {
        if (RuntimeMode.isStandalone(this) && !debugTools) {
            callFlow = new CallFlowPanel(this, this::exportDebugLog, () -> openDebugTools(true));
            return scroll(callFlow.body);
        }
        boolean standalone = RuntimeMode.isStandalone(this);
        LinearLayout root = standalone ? PhoneComponents.page(this, 16) : pageRoot();
        root.addView(standalone ? PhoneComponents.header(this, "调试工具与日志", () -> openDebugTools(false))
                : pageTitle("Debug 诊断", null));
        root.addView(smsAssistCard(), matchWithTop(14));
		if (CrashReportStore.hasReport(getFilesDir())) {
			LinearLayout crashCard = card(Color.rgb(57, 31, 36), 22);
			crashCard.setOrientation(LinearLayout.VERTICAL);
			crashCard.setPadding(dp(16), dp(15), dp(16), dp(15));
			TextView title = label("检测到上次闪退", 16, DANGER, Gravity.START);
			title.setTypeface(Typeface.DEFAULT_BOLD);
			crashCard.addView(title);
			crashCard.addView(label("报告已脱敏并保存在本机，只有点击发送后才会离开设备。",
					12, MUTED, Gravity.START), matchWithTop(4));
			LinearLayout crashActions = row();
			TextView send = secondaryButton("发送闪退报告");
			send.setTextColor(PRIMARY);
			send.setOnClickListener(ignored -> shareCrashReport());
			TextView remove = secondaryButton("删除报告");
			remove.setTextColor(DANGER);
			remove.setOnClickListener(ignored -> {
				CrashReportStore.clear(getFilesDir());
				toast("闪退报告已删除");
				showPage(Page.DEBUG);
			});
			crashActions.addView(send, weightedWithEnd(5));
			crashActions.addView(remove, weightedWithStart(5));
			crashCard.addView(crashActions, matchWithTop(12));
			root.addView(crashCard, matchWithTop(12));
		}
        root.addView(debugFilters(), matchWithTop(14));

        LinearLayout logCard = card(SURFACE, 22);
        logCard.setOrientation(LinearLayout.VERTICAL);
        logCard.setPadding(dp(12), dp(4), dp(12), dp(4));
        debugRows = column(0);
        lastRenderedDebugLog = null;
        lastRenderedDebugFilter = null;
        logCard.addView(debugRows);
        root.addView(logCard, matchWithTop(14));

        LinearLayout actions = row();
        TextView copy = secondaryButton("复制日志");
        copy.setOnClickListener(ignored -> copyDebugLog());
        TextView export = secondaryButton("导出诊断");
        export.setOnClickListener(ignored -> exportDebugLog());
        actions.addView(copy, weightedWithEnd(5));
        actions.addView(export, weightedWithStart(5));
        root.addView(actions, matchWithTop(12));

        TextView watchdogExport = secondaryButton("保存音频 Watchdog TXT");
        watchdogExport.setOnClickListener(ignored -> {
            Intent document = new Intent(Intent.ACTION_CREATE_DOCUMENT);
            document.addCategory(Intent.CATEGORY_OPENABLE);
            document.setType("text/plain");
            document.putExtra(Intent.EXTRA_TITLE, "AirSIM-audio-watchdog-" + System.currentTimeMillis() + ".txt");
            try { startActivityForResult(document, DIAGNOSTIC_TXT_REQUEST); }
            catch (RuntimeException error) { toast("无法打开文件保存窗口，请使用复制日志"); }
        });
        root.addView(watchdogExport, matchWithTop(8));
        root.addView(label("远程通话时每 2 秒复检静音状态，受控修复后再次验证。脱敏 VERBOSE 快照自动保存在本机；系统标志不能保证实际扬声器无声。",
                12, MUTED, Gravity.START), matchWithTop(8));

        LinearLayout live = card(SURFACE, 20);
        live.setOrientation(LinearLayout.HORIZONTAL);
        live.setGravity(Gravity.CENTER_VERTICAL);
        live.setPadding(dp(16), dp(14), dp(12), dp(14));
        LinearLayout liveCopy = column(0);
        liveCopy.addView(label("实时记录", 15, TEXT, Gravity.START));
        liveCopy.addView(label("自动刷新最新的日志信息", 12, MUTED, Gravity.START));
        live.addView(liveCopy, weighted());
        Switch toggle = new Switch(this);
        toggle.setChecked(realtimeLogging);
        toggle.setThumbTintList(ColorStateList.valueOf(PRIMARY));
        toggle.setOnCheckedChangeListener((ignored, enabled) -> {
            realtimeLogging = enabled;
            handler.removeCallbacks(debugRefresh);
            if (enabled) handler.post(debugRefresh);
        });
        live.addView(toggle);
        root.addView(live, matchWithTop(12));

        LinearLayout destructive = row();
        TextView refresh = secondaryButton("立即刷新");
        refresh.setOnClickListener(ignored -> refreshDebugLog());
        TextView clear = secondaryButton("清空日志");
        clear.setTextColor(DANGER);
        clear.setOnClickListener(ignored -> { BridgeLog.clear(); refreshDebugLog(); });
        destructive.addView(refresh, weightedWithEnd(5));
        destructive.addView(clear, weightedWithStart(5));
        root.addView(destructive, matchWithTop(10));
        refreshDebugLog();
        return scroll(root);
    }

    private View settingsPage() {
        if (RuntimeMode.isStandalone(this)) {
            if (settingsGroup == null) {
                readPairingSummary();
                phoneSettings = new PhoneSettings(this, this::openSettings, () -> showFeatureDetails(Feature.PUSH),
                        this::openVoBLEAuthenticationPage, dialerRoleHeld(), DefaultSMSRole.held(this));
                refreshOverview();
                return scroll(phoneSettings.body);
            }
            LinearLayout root = PhoneComponents.page(this, 16);
            root.addView(PhoneComponents.header(this, settingsGroup.title, () -> openSettings(null)));
            switch (settingsGroup) {
                case DEVICE -> addDeviceSettings(root);
                case ROLES -> addRolesSettings(root);
                case ACCOUNT -> addAccountSettings(root);
                case SMS -> addSmsSettings(root);
                case BRIDGE -> addBridgeSettings(root);
                case AUDIO -> addAudioSettings(root);
                case NETWORK -> addNetworkSettings(root);
                case AGENT -> addAgentSettings(root);
                case DIAGNOSTICS -> addDiagnosticSettings(root);
                case ABOUT -> addAboutSettings(root);
            }
            refreshShizukuStatus();
            return scroll(root);
        }
        LinearLayout root = pageRoot();
        root.addView(pageTitle("设置", null));
        addAgentSettings(root);
        addAccountSettings(root);
        addBluetoothSettings(root);
        addSmsSettings(root);
        addAvfSettings(root);
        addBridgeSettings(root);
        addAudioSettings(root);
        addNetworkSettings(root);
        addDiagnosticSettings(root);
        addAboutSettings(root);
        refreshShizukuStatus();
        return scroll(root);
    }

    private void addRolesSettings(LinearLayout root) {
        root.addView(sectionTitle("本机电话与短信"),matchWithTop(18));
        LinearLayout nativeCard=card(SURFACE,22);nativeCard.setOrientation(LinearLayout.VERTICAL);nativeCard.setPadding(dp(16),dp(16),dp(16),dp(16));
        TextView dialRole=secondaryButton(dialerRoleHeld()?"已是默认电话应用":"设为默认电话应用");dialRole.setOnClickListener(v->requestDialerRole());nativeCard.addView(dialRole);
        TextView smsRole=secondaryButton(DefaultSMSRole.held(this)?"已是默认短信应用":"设为默认短信应用");smsRole.setOnClickListener(v->DefaultSMSRole.request(this));nativeCard.addView(smsRole,matchWithTop(8));
        nativeCard.addView(description("由系统确认后接管本机电话或短信；可随时在系统默认应用设置中更改。彩信下载与发送可能产生运营商费用。"),matchWithTop(8));TextView licenses=secondaryButton("彩信组件开源许可");licenses.setOnClickListener(v->{int res=getResources().getIdentifier("aosp_mms_license","raw",getPackageName());try(java.io.InputStream in=getResources().openRawResource(res)){java.io.ByteArrayOutputStream out=new java.io.ByteArrayOutputStream();byte[] b=new byte[4096];int n;while((n=in.read(b))!=-1)out.write(b,0,n);new AlertDialog.Builder(this).setTitle("Apache License 2.0").setMessage(new String(out.toByteArray(),java.nio.charset.StandardCharsets.UTF_8)).setPositiveButton("关闭",null).show();}catch(java.io.IOException error){toast("许可文本暂时无法打开");}});nativeCard.addView(licenses,matchWithTop(8));root.addView(nativeCard,matchWithTop(10));
    }

    private void addAgentSettings(LinearLayout root) {
        boolean standaloneRuntime = RuntimeMode.isStandalone(this);
        root.addView(sectionTitle(RuntimeMode.agentLabel(this)), matchWithTop(18));
        LinearLayout agentCard = card(SURFACE, 22);
        agentCard.setOrientation(LinearLayout.VERTICAL);
        agentCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        if (standaloneRuntime) {
            agentCard.addView(label("Agent 运行在本 APK 的前台服务中，不使用 AVF、Linux Terminal、8575 或 8576。",
                    14, TEXT, Gravity.START));
        } else {
            endpoint = input("Agent 地址", InputType.TYPE_CLASS_TEXT);
            endpoint.setText(AppConfig.endpoint(this));
            agentCard.addView(endpoint);
            token = input("控制令牌", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
            token.setText(AppConfig.token(this));
            agentCard.addView(token, matchWithTop(10));
        }
        selectedMode = AppConfig.mode(this);
        agentCard.addView(modeSelector(), matchWithTop(12));
        TextView save = primaryButton(standaloneRuntime ? "保存模式并启动内置 Agent" : "保存配置并启动守护", BLUE);
        save.setOnClickListener(ignored -> saveConfiguration());
        agentCard.addView(save, matchWithTop(12));
        root.addView(agentCard, matchWithTop(10));
    }

    private void addAccountSettings(LinearLayout root) {
        if (!RuntimeMode.isStandalone(this)) root.addView(sectionTitle("默认通话卡"), matchWithTop(22));
        LinearLayout callAccountCard = card(SURFACE, 22);
        callAccountCard.setOrientation(LinearLayout.VERTICAL);
        callAccountCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        DefaultCallAccount.Snapshot accounts = DefaultCallAccount.snapshot(this);
        String accountKey = DefaultCallAccount.selectedKey(this);
        boolean available = accountKey.isEmpty() || accounts.accounts().stream()
                .anyMatch(account -> account.key().equals(accountKey));
        callAccountCard.addView(label(DefaultCallAccount.selectedLabel(this)
                + (available ? "" : " · 当前不可用"), 14, available ? TEXT : WARNING, Gravity.START));
        callAccountCard.addView(description("用于 AirSIM 蓝牙、VoWLAN 与云端拨号，不改变系统通话卡或短信卡。"
                + "指定卡关闭或移除时会停止拨号，请重新选择。"), matchWithTop(6));
        if (!accounts.error().isEmpty()) {
            callAccountCard.addView(description(accounts.error()), matchWithTop(6));
        } else if (accounts.accounts().isEmpty()) {
            callAccountCard.addView(description("没有已启用的蜂窝通话卡"), matchWithTop(6));
        }
        TextView chooseAccount = secondaryButton("选择默认通话卡");
        chooseAccount.setOnClickListener(ignored -> chooseDefaultCallAccount());
        callAccountCard.addView(chooseAccount, matchWithTop(10));
        if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
            TextView grantAccountPermission = secondaryButton("授权读取通话卡");
            grantAccountPermission.setOnClickListener(ignored -> requestPermissions(
                    new String[] {Manifest.permission.READ_PHONE_STATE}, CALL_ACCOUNT_PERMISSION_REQUEST));
            callAccountCard.addView(grantAccountPermission, matchWithTop(10));
        }
        root.addView(callAccountCard, matchWithTop(10));
    }

    private void addBluetoothSettings(LinearLayout root) {
        root.addView(sectionTitle("VoBLE 蓝牙认证"), matchWithTop(22));
        LinearLayout voBLECard = card(SURFACE, 22);
        voBLECard.setOrientation(LinearLayout.VERTICAL);
        voBLECard.setPadding(dp(16), dp(16), dp(16), dp(16));
        boolean voBLEPaired = com.airsim.phonecontrol.voble.VoBLEGatewayService
                .hasStoredCredential(this);
        voBLECard.addView(label(voBLEPaired ? "已保存 iPhone 认证凭据" : "尚未保存认证凭据",
                14, voBLEPaired ? PRIMARY : MUTED, Gravity.START));
        voBLECard.addView(description("管理六位安全码认证、旧凭据恢复与双端取消配对。"),
                matchWithTop(6));
        TextView configureVoBLE = secondaryButton("打开 VoBLE 认证配置");
        configureVoBLE.setOnClickListener(ignored -> openVoBLEAuthenticationPage());
        voBLECard.addView(configureVoBLE, matchWithTop(10));
        root.addView(voBLECard, matchWithTop(10));
    }

    private void addSmsSettings(LinearLayout root) {
		root.addView(sectionTitle("短信收件箱兜底"), matchWithTop(22));
		LinearLayout smsCard = card(SURFACE, 22);
		smsCard.setOrientation(LinearLayout.VERTICAL);
		smsCard.setPadding(dp(16), dp(16), dp(16), dp(16));
		boolean inboxGranted = checkSelfPermission(Manifest.permission.READ_SMS)
				== PackageManager.PERMISSION_GRANTED;
		smsCard.addView(label(inboxGranted ? "读取短信已授权 · 仅扫描新收到的短信"
				: "未授权 · 继续使用短信广播接收", 14, TEXT, Gravity.START));
		smsCard.addView(description("可选权限；用于广播未送达时补取新短信，不导入历史短信。"), matchWithTop(6));
		if (inboxGranted) {
			smsCard.addView(new XiaomiSmsNotice(this, null), matchWithTop(12));
		} else {
			TextView permissionAction = secondaryButton("在系统设置中授权读取短信");
			permissionAction.setOnClickListener(ignored -> startActivity(new Intent(
					Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
					Uri.parse("package:" + getPackageName()))));
			smsCard.addView(permissionAction, matchWithTop(10));
		}
		root.addView(smsCard, matchWithTop(10));
    }

    private void addAvfSettings(LinearLayout root) {
		root.addView(sectionTitle("AVF Linux 首次安装"), matchWithTop(22));
		LinearLayout bootstrapCard = card(SURFACE, 22);
		bootstrapCard.setOrientation(LinearLayout.VERTICAL);
		bootstrapCard.setPadding(dp(16), dp(16), dp(16), dp(16));
		AVFEnvironmentDetector.Snapshot avf = AVFEnvironmentDetector.inspect(this);
		bootstrapCard.addView(label(avfEnvironmentSummary(avf), 14, TEXT, Gravity.START));
		TextView installCommand = label(AVFStartupPolicy.installCommand(), 12, MUTED, Gravity.START);
		installCommand.setTextIsSelectable(true);
		installCommand.setPadding(0, dp(10), 0, dp(4));
		bootstrapCard.addView(installCommand);
		LinearLayout bootstrapActions = row();
		TextView copyInstall = secondaryButton("复制一键安装命令");
		copyInstall.setOnClickListener(ignored -> copyAVFInstallCommand());
		TextView openLinux = secondaryButton(avf.state() == AVFStartupPolicy.State.RUNNING
				? "打开 Linux Terminal" : "启动 Linux Terminal");
		openLinux.setOnClickListener(ignored -> openAVFTerminalOrSettings());
		bootstrapActions.addView(copyInstall, weightedWithEnd(5));
		bootstrapActions.addView(openLinux, weightedWithStart(5));
		bootstrapCard.addView(bootstrapActions, matchWithTop(10));
		TextView developerOptions = secondaryButton("打开开发者选项");
		developerOptions.setOnClickListener(ignored -> AVFEnvironmentActions.openDeveloperOptions(this));
		bootstrapCard.addView(developerOptions, matchWithTop(10));
		root.addView(bootstrapCard, matchWithTop(10));

		root.addView(sectionTitle("AVF Agent 管理"), matchWithTop(22));
		LinearLayout installerCard = card(SURFACE, 22);
		installerCard.setOrientation(LinearLayout.VERTICAL);
		installerCard.setPadding(dp(16), dp(16), dp(16), dp(16));
		installerStatus = label("正在读取 installerd 状态…", 13, MUTED, Gravity.START);
		installerCard.addView(installerStatus);
		TextView updateAgent = primaryButton("检查并安装最新 Agent", BLUE);
		updateAgent.setOnClickListener(ignored -> runAgentMaintenance("update"));
		installerCard.addView(updateAgent, matchWithTop(12));
		LinearLayout installerActions = row();
		TextView repairAgent = secondaryButton("修复当前版本");
		repairAgent.setOnClickListener(ignored -> runAgentMaintenance("repair"));
		TextView rollbackAgent = secondaryButton("回滚上一版本");
		rollbackAgent.setTextColor(WARNING);
		rollbackAgent.setOnClickListener(ignored -> runAgentMaintenance("rollback"));
		installerActions.addView(repairAgent, weightedWithEnd(5));
		installerActions.addView(rollbackAgent, weightedWithStart(5));
		installerCard.addView(installerActions, matchWithTop(10));
		root.addView(installerCard, matchWithTop(10));
		refreshInstallerStatus();
    }

    private void addBridgeSettings(LinearLayout root) {
        root.addView(sectionTitle("Shizuku / Root 权限与 PCM 桥"), matchWithTop(22));
        LinearLayout shizukuCard = card(SURFACE, 22);
        shizukuCard.setOrientation(LinearLayout.VERTICAL);
        shizukuCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        shizukuStatus = label("", 14, TEXT, Gravity.START);
        shizukuCard.addView(shizukuStatus);
        shizukuCard.addView(description("通话音频桥需要 Shizuku 或 KernelSU Root。自动模式优先 Root，失败回 Shizuku。"), matchWithTop(6));

        privilegeChannelGroup = new RadioGroup(this);
        privilegeChannelGroup.setOrientation(RadioGroup.VERTICAL);
        privilegeChannelGroup.setId(View.generateViewId());
        privilegeChannelIDs.clear();
        PrivilegeChannelPreference.Channel currentChannel = PrivilegeChannelPreference.get(this);
        for (PrivilegeChannelPreference.Channel channel : PrivilegeChannelPreference.Channel.values()) {
            RadioButton option = new RadioButton(this);
            option.setText(PrivilegeChannelPreference.label(channel));
            option.setTextColor(TEXT);
            option.setButtonTintList(ColorStateList.valueOf(PRIMARY));
            option.setId(View.generateViewId());
            privilegeChannelIDs.put(option.getId(), channel);
            privilegeChannelGroup.addView(option);
            if (channel == currentChannel) option.setChecked(true);
        }
        privilegeChannelGroup.setOnCheckedChangeListener((group, checkedId) -> {
            if (updatingPrivilegeChannel) return;
            PrivilegeChannelPreference.Channel selected = privilegeChannelIDs.get(checkedId);
            if (selected == null) return;
            ShizukuBridgeManager.get(this).setPrivilegeChannel(selected);
            refreshShizukuStatus();
            toast("权限通道已切换");
        });
        shizukuCard.addView(privilegeChannelGroup, matchWithTop(8));
        shizukuCard.addView(description("切换通道会重建 PCM 桥；选择 Root 后首次会请求 KernelSU 授权。"), matchWithTop(4));

        LinearLayout shizukuActions = row();
        TextView authorize = secondaryButton("授权并启动");
        authorize.setOnClickListener(ignored -> {
            ShizukuBridgeManager.get(this).requestPermission();
            refreshShizukuStatus();
        });
        TextView open = secondaryButton("打开 Shizuku");
        open.setOnClickListener(ignored -> {
            ShizukuBridgeManager.get(this).openShizuku();
            refreshShizukuStatus();
        });
        shizukuActions.addView(authorize, weightedWithEnd(5));
        shizukuActions.addView(open, weightedWithStart(5));
        shizukuCard.addView(shizukuActions, matchWithTop(12));

        LinearLayout rootActions = row();
        TextView rootAuth = secondaryButton("Root 授权 / 重试");
        rootAuth.setOnClickListener(ignored -> {
            ShizukuBridgeManager.get(this).requestRootPermission();
            refreshShizukuStatus();
            toast("正在请求 Root 授权");
        });
        TextView refreshChannel = secondaryButton("刷新通道状态");
        refreshChannel.setOnClickListener(ignored -> refreshShizukuStatus());
        rootActions.addView(rootAuth, weightedWithEnd(5));
        rootActions.addView(refreshChannel, weightedWithStart(5));
        shizukuCard.addView(rootActions, matchWithTop(10));
        root.addView(shizukuCard, matchWithTop(10));
    }

    private void addAudioSettings(LinearLayout root) {
        root.addView(sectionTitle("远端通话音量与本机声音"), matchWithTop(22));
        LinearLayout volumeCard = card(SURFACE, 22);
        volumeCard.setOrientation(LinearLayout.VERTICAL);
        volumeCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        volumeCard.addView(description("部分手机的通话音量也会影响转发给 iPhone 的声音。此设置适用于 VoWLAN、VoBLE 和使用此音频桥的云端通话。"));
        RadioGroup volumeChoices = new RadioGroup(this);
        String[] volumeKeys = {"auto", "preserve", "minimum", "minimum_mic_mute", "vendor_rx"};
        String[] volumeLabels = {
                "自动适配",
                "保留通话音量 · 优先远端声音",
                "降低本机声音 · 最低非零音量",
                "防回声 · 最低音量并静音本机麦克风",
                "厂商通话静音 · 仅本机输出（实验）"
        };
        java.util.Map<Integer, String> volumeIDs = new java.util.HashMap<>();
        for (int index = 0; index < volumeKeys.length; index++) {
            if ("vendor_rx".equals(volumeKeys[index]) && !RuntimeMode.isStandalone(this)) continue;
            RadioButton option = new RadioButton(this);
            option.setId(View.generateViewId()); option.setText(volumeLabels[index]);
            option.setTextColor(TEXT); option.setButtonTintList(ColorStateList.valueOf(PRIMARY));
            volumeIDs.put(option.getId(), volumeKeys[index]); volumeChoices.addView(option);
            if (volumeKeys[index].equals(AppConfig.callAudioVolumeSelection(this))) option.setChecked(true);
        }
        TextView volumeExplanation = description(callAudioVolumeExplanation());
        volumeChoices.setOnCheckedChangeListener((group, id) -> {
            String choice = volumeIDs.get(id);
            if (choice == null) return;
            String currentChoice = AppConfig.callAudioVolumeSelection(this);
            if (choice.equals(currentChoice)) return;
            if ("vendor_rx".equals(choice) && !CallRepository.callIDs().isEmpty()) {
                for (var option : volumeIDs.entrySet()) {
                    if (currentChoice.equals(option.getValue())) { group.check(option.getKey()); break; }
                }
                toast("请在通话结束后开启厂商静音");
                return;
            }
            AppConfig.setCallAudioVolumeSelection(this, choice);
            AirSIMInCallService.volumePreferenceChanged(this);
            volumeExplanation.setText(callAudioVolumeExplanation());
            toast("音量偏好已保存，正在应用");
        });
        volumeCard.addView(volumeChoices, matchWithTop(8));
        volumeCard.addView(volumeExplanation, matchWithTop(6));
        if (RuntimeMode.isStandalone(this)) {
            addAudioCompatibilitySettings(volumeCard);
            Switch handsfree = new Switch(this);
            handsfree.setText("虚拟免提 · 系统音频重定向（实验，最低 Android 13）");
            handsfree.setEnabled(Build.VERSION.SDK_INT >= 33);
            handsfree.setTextColor(handsfree.isEnabled() ? TEXT : MUTED);
            handsfree.setMinHeight(dp(48));
            handsfree.setChecked(AppConfig.virtualHandsfree(this));
            volumeCard.addView(handsfree, matchWithTop(8));
            Runnable refreshUplink = addMixedUplinkSetting(volumeCard, volumeChoices, volumeExplanation);
            handsfree.setOnCheckedChangeListener((button, enabled) -> {
                if (enabled == AppConfig.virtualHandsfree(this)) return;
                if (!CallRepository.callIDs().isEmpty()) {
                    button.setChecked(!enabled);
                    toast("请在通话结束后切换虚拟免提");
                    return;
                }
                AppConfig.virtualHandsfree(this, enabled);
                refreshUplink.run();
                ShizukuBridgeManager.get(this).refreshCallAudioVolumePolicy();
                AirSIMInCallService.refreshAudioPolicy();
                toast(enabled ? "下次远端通话将尝试系统音频重定向" : "已恢复默认 PCM 通道");
            });
        }
        if (RuntimeMode.isStandalone(this) && Build.VERSION.SDK_INT >= 33) {
            volumeCard.addView(description("仅已接通的远端通话尝试使用。需要系统授权和机型支持，启动不成功时尝试原 PCM 桥。"
                    + "不会添加蓝牙设备。"), matchWithTop(2));
            TextView probe = secondaryButton("检测虚拟免提支持情况");
            TextView outcome = description("");
            outcome.setVisibility(View.GONE);
            probe.setOnClickListener(v -> {
                probe.setEnabled(false);
                outcome.setVisibility(View.VISIBLE);
                outcome.setText("正在检测系统通话接口…");
                DIAGNOSTIC_WORKER.execute(() -> {
                    String result = ShizukuBridgeManager.get(getApplicationContext()).probeHandsfree();
                    runOnUiThread(() -> {
                        if (isDestroyed() || isFinishing()) return;
                        outcome.setText(result);
                        probe.setEnabled(true);
                    });
                });
            });
            volumeCard.addView(probe, matchWithTop(4));
            volumeCard.addView(outcome, matchWithTop(2));
        }
        root.addView(volumeCard, matchWithTop(10));
    }

    private void addNetworkSettings(LinearLayout root) {
        root.addView(sectionTitle("私有网络与端口"), matchWithTop(22));
        LinearLayout networkCard = card(SURFACE, 22);
        networkCard.setOrientation(LinearLayout.VERTICAL);
        networkCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        networkCard.addView(description("内置已支持 10/8、172.16/12、192.168/16、169.254/16、100.64/10（Tailscale）。"
                + "如局域网使用其他网段，请在此追加，例如 30.0.0.0/8。"), matchWithTop(0));
        EditText rangesInput = new EditText(this);
        rangesInput.setText(NetworkSettings.rangesText(this));
        rangesInput.setHint("例如 30.0.0.0/8, 100.64.0.0/10");
        rangesInput.setTextColor(TEXT);
        rangesInput.setHintTextColor(MUTED);
        rangesInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
        networkCard.addView(rangesInput, matchWithTop(10));

        networkCard.addView(description("首选端口（1024–65535；被占用或受限时会自动改用空闲端口，"
                + "Bonjour 通告实际端口）。留 0 表示自动选择。"), matchWithTop(12));
        EditText controlInput = portField("VoWLAN 控制端口", NetworkSettings.controlPort(this));
        networkCard.addView(controlInput, matchWithTop(8));
        EditText pcmInput = portField("VoWLAN PCM 端口", NetworkSettings.pcmPort(this));
        networkCard.addView(pcmInput, matchWithTop(6));
        EditText pairingInput = portField("配对端口（0 = 自动）", NetworkSettings.pairingPort(this));
        networkCard.addView(pairingInput, matchWithTop(6));

        TextView saveNetwork = primaryButton("保存网络与端口设置", BLUE);
        saveNetwork.setOnClickListener(ignored -> {
            String text = rangesInput.getText().toString().trim();
            java.util.List<String> invalid = new java.util.ArrayList<>();
            for (String item : text.split("[,\\s]+")) {
                if (!item.isEmpty() && PrivateNetworkPolicy.parse(item) == null) invalid.add(item);
            }
            if (!invalid.isEmpty()) {
                toast("网段格式无效：" + String.join(", ", invalid));
                return;
            }
            int control = parsePort(controlInput, NetworkSettings.DEFAULT_CONTROL_PORT);
            int pcm = parsePort(pcmInput, NetworkSettings.DEFAULT_PCM_PORT);
            int pairing = parsePort(pairingInput, NetworkSettings.DEFAULT_PAIRING_PORT);
            if (control < 0 || pcm < 0 || pairing < 0) {
                toast("端口需在 1024–65535 之间，配对端口可填 0");
                return;
            }
            if (control == pcm) {
                toast("控制端口与 PCM 端口不能相同");
                return;
            }
            NetworkSettings.setRangesText(this, text);
            NetworkSettings.setPorts(this, control, pcm, pairing);
            VoWLANGatewayService.restartAfterSettingsChange(this);
            toast("已保存；VoWLAN 网关正在按新端口重启");
        });
        networkCard.addView(saveNetwork, matchWithTop(14));
        root.addView(networkCard, matchWithTop(10));
    }

    private void addDiagnosticSettings(LinearLayout root) {
        root.addView(sectionTitle("电话角色与诊断"), matchWithTop(22));
        TextView dialer = secondaryButton("设为默认电话应用");
        dialer.setOnClickListener(ignored -> requestDialerRole());
        root.addView(dialer, matchWithTop(10));
        TextView agent = secondaryButton("刷新 Agent 状态");
        agent.setOnClickListener(ignored -> refreshAgent(true));
        root.addView(agent, matchWithTop(10));
        agentRefreshResult = label(agentRefreshMessage, 12, agentRefreshColor, Gravity.START);
        agentRefreshResult.setPadding(dp(12), dp(8), dp(12), dp(8));
        agentRefreshResult.setBackground(rounded(SURFACE, 12, BORDER, 1));
        root.addView(agentRefreshResult, matchWithTop(6));
        TextView heartbeat = secondaryButton("立即发送云端心跳");
        TextView heartbeatResult = description("仅检查注册和心跳，不拨号、不发送短信；纯本地模式下禁止发送。");
        heartbeat.setOnClickListener(ignored -> {
            if (!heartbeat.isEnabled()) return;
            heartbeat.setEnabled(false);
            heartbeatResult.setText("正在发送，请稍候…");
            new Thread(() -> {
                String message;
                try {
                    if (RelayEgressGate.shared.isBlocked()) throw new IllegalStateException("纯本地模式已开启，禁止发送云端心跳");
                    if (RuntimeMode.isStandalone(this)) StandaloneAgentService.sendManualHeartbeat();
                    else if (!new JSONObject(new AgentClient(this).sendHeartbeat()).optBoolean("accepted", false))
                        throw new IllegalStateException("Agent 未确认心跳已被接受，请升级 Agent 后重试");
                    message = "Relay 已接受心跳，请在 iPhone 重新运行云端自检。此结果不代表通话链路已通过。";
                } catch (Exception error) {
                    message = "心跳发送失败：" + DebugRedactor.sanitize(String.valueOf(error.getMessage()));
                    BridgeLog.error("manual_heartbeat_failed", error);
                }
                final String result = message;
                runOnUiThread(() -> { heartbeat.setEnabled(true); heartbeatResult.setText(result); });
            }, "AirSIMManualHeartbeat").start();
        });
        root.addView(heartbeat, matchWithTop(10));
        root.addView(heartbeatResult, matchWithTop(6));

        CheckBox debugEnabled = new CheckBox(this);
        debugEnabled.setText("启用 Debug 模式");
        debugEnabled.setTextColor(TEXT);
        debugEnabled.setButtonTintList(ColorStateList.valueOf(PRIMARY));
        debugEnabled.setChecked(AppConfig.debugEnabled(this));
        debugEnabled.setOnCheckedChangeListener((ignored, enabled) -> {
            BridgeLog.setDebugEnabled(this, enabled);
            toast(enabled ? "Debug 日志已开启" : "Debug 日志已关闭");
        });
        root.addView(debugEnabled, matchWithTop(14));
    }

    private void addAboutSettings(LinearLayout root) {
        root.addView(sectionTitle("关于"), matchWithTop(22));
        LinearLayout aboutCard = card(SURFACE, 22);
        aboutCard.setOrientation(LinearLayout.VERTICAL);
        aboutCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        aboutCard.addView(label("AirSIM · " + RuntimeMode.agentLabel(this), 16, TEXT, Gravity.START));
        TextView version = label("版本 " + AppInformation.version(this), 14, MUTED, Gravity.START);
        version.setTextIsSelectable(true);
        aboutCard.addView(version, matchWithTop(6));
        TextView notes = secondaryButton("当前版本更新内容");
        notes.setOnClickListener(ignored -> appUpdates.showNotes(() -> {}));
        aboutCard.addView(notes, matchWithTop(10));
        TextView appCheck = secondaryButton("检查应用更新");
        appCheck.setOnClickListener(ignored -> appUpdates.check(true));
        aboutCard.addView(appCheck, matchWithTop(10));
        aboutCard.addView(description(appUpdates.status()), matchWithTop(6));
        TextView repository = secondaryButton("GitHub 仓库");
        repository.setOnClickListener(ignored -> openProjectURL(AppInformation.REPOSITORY_URL));
        aboutCard.addView(repository, matchWithTop(12));
        TextView releases = secondaryButton("版本发布与下载");
        releases.setOnClickListener(ignored -> openProjectURL(AppInformation.RELEASES_URL));
        aboutCard.addView(releases, matchWithTop(10));
        root.addView(aboutCard, matchWithTop(10));

        root.addView(sectionTitle("反馈"), matchWithTop(22));
        LinearLayout feedbackCard = card(SURFACE, 22);
        feedbackCard.setOrientation(LinearLayout.VERTICAL);
        feedbackCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        feedbackCard.addView(description("仅手动上传脱敏日志到 Notion；不上传短信内容或密钥。"));
        EditText feedbackDescription = input("用户描述（可选）", InputType.TYPE_CLASS_TEXT
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        feedbackDescription.setSingleLine(false);
        feedbackDescription.setMinLines(2);
        feedbackDescription.setText(FeedbackUploader.description(this));
        feedbackCard.addView(feedbackDescription, matchWithTop(10));
        feedbackCard.addView(feedbackPasteButton(feedbackDescription, "粘贴到描述"), matchWithTop(6));
        EditText feedbackRemark = input("备注（可选）", InputType.TYPE_CLASS_TEXT
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        feedbackRemark.setSingleLine(false);
        feedbackRemark.setMinLines(2);
        feedbackRemark.setText(FeedbackUploader.remark(this));
        feedbackCard.addView(feedbackRemark, matchWithTop(8));
        feedbackCard.addView(feedbackPasteButton(feedbackRemark, "粘贴到备注"), matchWithTop(6));
        TextView uploadFeedback = secondaryButton("保存并立即上传反馈");
        uploadFeedback.setOnClickListener(ignored -> {
            FeedbackUploader.setFields(this, feedbackDescription.getText().toString(),
                    feedbackRemark.getText().toString());
            FeedbackUploader.submit(this, "manual", "manual:" + UUID.randomUUID());
            toast("反馈已提交，正在上传");
        });
        feedbackCard.addView(uploadFeedback, matchWithTop(12));
        root.addView(feedbackCard, matchWithTop(10));
    }

    private TextView feedbackPasteButton(EditText input, String title) {
        input.setLongClickable(true);
        input.setSelectAllOnFocus(false);
        input.setGravity(Gravity.TOP | Gravity.START);
        TextView button = secondaryButton(title);
        button.setOnClickListener(ignored -> {
            ClipboardManager clipboard = getSystemService(ClipboardManager.class);
            android.content.ClipData clip = clipboard == null ? null : clipboard.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0 || clip.getItemAt(0).getText() == null) {
                toast("剪贴板没有可粘贴的文字"); return;
            }
            int start = Math.max(0, input.getSelectionStart());
            int end = Math.max(0, input.getSelectionEnd());
            input.getText().replace(Math.min(start, end), Math.max(start, end), clip.getItemAt(0).getText());
            input.requestFocus();
        });
        return button;
    }

    private void openProjectURL(String url) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
        } catch (android.content.ActivityNotFoundException ignored) {
            toast("没有可打开网页的浏览器");
        }
    }

    private void openPairingPage() {
        stopPairingServer();
        handler.removeCallbacks(debugRefresh);
        voBLEAuthenticationVisible = false;
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        bottomBar.setVisibility(View.GONE);
        contentHost.removeAllViews();
        contentHost.addView(pairingPage(), new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        startPairing();
    }

    private void openVoBLEAuthenticationPage() {
        stopPairingServer();
        handler.removeCallbacks(debugRefresh);
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        voBLEAuthenticationVisible = true;
        bottomBar.setVisibility(View.GONE);
        contentHost.removeAllViews();
        contentHost.addView(voBLEAuthenticationPage(), new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        handler.post(voBLEAuthenticationRefresh);
    }

    private View voBLEAuthenticationPage() {
        LinearLayout root = pageRoot();
        TextView back = label("‹", 40, TEXT, Gravity.START);
        back.setContentDescription("返回设置");
        back.setOnClickListener(ignored -> {
            bottomBar.setVisibility(View.VISIBLE);
            showPage(currentPage);
        });
        root.addView(back, new LinearLayout.LayoutParams(dp(56), dp(52)));

        TextView title = label("VoBLE 认证", 30, TEXT, Gravity.START);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title, matchWithTop(8));
        root.addView(description("蓝牙是独立连接模式；认证凭据不会影响 VoWLAN 或云端 Relay。"),
                matchWithTop(6));

        boolean permissions = hasVoBLEPermissions();
        boolean paired = com.airsim.phonecontrol.voble.VoBLEGatewayService
                .hasStoredCredential(this);
        LinearLayout statusCard = card(SURFACE, 22);
        statusCard.setOrientation(LinearLayout.VERTICAL);
        statusCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        statusCard.addView(overline("认证状态"));
        voBLEAuthenticationStatusView = label(
                MainScreenPresentation.voBLEAuthenticationStatus(
                        paired,
                        com.airsim.phonecontrol.voble.VoBLEGatewayService.isAuthenticated(),
                        com.airsim.phonecontrol.voble.VoBLEGatewayService.pendingPairingCode()),
                19, paired ? PRIMARY : WARNING, Gravity.START);
        statusCard.addView(voBLEAuthenticationStatusView, matchWithTop(7));
        statusCard.addView(label(permissions ? "蓝牙权限：已授权" : "蓝牙权限：需要授权",
                13, permissions ? MUTED : WARNING, Gravity.START), matchWithTop(7));
        voBLEDiagnosticsView = label(
                com.airsim.phonecontrol.voble.VoBLEGatewayService.diagnosticsSummary(),
                13, MUTED, Gravity.START);
        statusCard.addView(voBLEDiagnosticsView, matchWithTop(7));
        statusCard.addView(overline("六位安全码"), matchWithTop(18));
        voBLEPairingCodeView = label(
                MainScreenPresentation.voBLEPairingCode(
                        com.airsim.phonecontrol.voble.VoBLEGatewayService.pendingPairingCode()),
                28, MUTED, Gravity.CENTER);
        voBLEPairingCodeView.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        statusCard.addView(voBLEPairingCodeView, matchWithTop(8));
        root.addView(statusCard, matchWithTop(18));

        LinearLayout flowCard = card(SURFACE, 22);
        flowCard.setOrientation(LinearLayout.VERTICAL);
        flowCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        flowCard.addView(overline("认证流程"));
        flowCard.addView(label("1. iPhone 扫描并连接此 Android Agent\n"
                        + "2. 两端核对同一组六位安全码\n"
                        + "3. 确认后保存应用层密钥并开放拨号与 PCM 音频",
                14, TEXT, Gravity.START), matchWithTop(8));
        flowCard.addView(description("如果 iPhone 显示 already paired 或认证失败，表示两端旧密钥不一致。"
                + "请在此页清除旧凭据，再回到 iPhone 重新配对。"), matchWithTop(10));
        root.addView(flowCard, matchWithTop(12));

        TextView restart = secondaryButton("重启 VoBLE 服务");
        restart.setOnClickListener(ignored -> {
            com.airsim.phonecontrol.voble.VoBLEGatewayService.start(this);
            toast("VoBLE 服务已启动");
            openVoBLEAuthenticationPage();
        });
        root.addView(restart, matchWithTop(16));

        voBLEClearCredentialButton = secondaryButton("清除 VoBLE 配对凭据");
        voBLEClearCredentialButton.setTextColor(paired ? DANGER : MUTED);
        voBLEClearCredentialButton.setEnabled(paired);
        voBLEClearCredentialButton.setOnClickListener(ignored -> new AlertDialog.Builder(this)
                .setTitle("清除旧的 VoBLE 配对？")
                .setMessage("仅删除蓝牙认证密钥并结束当前 VoBLE 会话；不会清除 VoWLAN、Relay 或通话记录。")
                .setPositiveButton("清除并重新配对", (dialog, which) -> {
                    com.airsim.phonecontrol.voble.VoBLEGatewayService.clearStoredCredential(this);
                    handler.postDelayed(() -> {
                        toast("VoBLE 旧凭据已清除");
                        openVoBLEAuthenticationPage();
                    }, 150);
                })
                .setNegativeButton("取消", null)
                .show());
        root.addView(voBLEClearCredentialButton, matchWithTop(10));
        return scroll(root);
    }

    private void renderVoBLEAuthenticationStatus() {
        boolean stored = com.airsim.phonecontrol.voble.VoBLEGatewayService
                .hasStoredCredential(this);
        boolean authenticated = com.airsim.phonecontrol.voble.VoBLEGatewayService.isAuthenticated();
        String pairingCode = com.airsim.phonecontrol.voble.VoBLEGatewayService.pendingPairingCode();
        if (voBLEAuthenticationStatusView != null) {
            voBLEAuthenticationStatusView.setText(MainScreenPresentation.voBLEAuthenticationStatus(
                    stored, authenticated, pairingCode));
            voBLEAuthenticationStatusView.setTextColor(
                    authenticated || stored ? PRIMARY : WARNING);
        }
        if (voBLEPairingCodeView != null) {
            String formatted = MainScreenPresentation.formatPairingCode(pairingCode);
            voBLEPairingCodeView.setText(MainScreenPresentation.voBLEPairingCode(pairingCode));
            voBLEPairingCodeView.setTextColor("--- ---".equals(formatted) ? MUTED : PRIMARY);
        }
        if (voBLEDiagnosticsView != null) {
            voBLEDiagnosticsView.setText(
                    com.airsim.phonecontrol.voble.VoBLEGatewayService.diagnosticsSummary());
        }
        if (voBLEClearCredentialButton != null) {
            voBLEClearCredentialButton.setEnabled(stored);
            voBLEClearCredentialButton.setTextColor(stored ? DANGER : MUTED);
        }
    }

    private View pairingPage() {
        LinearLayout root = pageRoot();
        TextView back = label("‹", 40, TEXT, Gravity.START);
        back.setContentDescription("返回");
        back.setOnClickListener(ignored -> {
            stopPairingServer();
            showPage(currentPage);
        });
        root.addView(back, new LinearLayout.LayoutParams(dp(56), dp(52)));

        TextView title = label("一次性配对", 30, TEXT, Gravity.START);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title, matchWithTop(8));
        root.addView(description("让 iPhone 连接同一 Wi-Fi 或本机热点，再打开 AirSIM 的自动发现配对。"), matchWithTop(6));

        nearbyCard = card(SURFACE, 22);
        nearbyCard.setOrientation(LinearLayout.VERTICAL);
        nearbyCard.setPadding(dp(18), dp(16), dp(18), dp(16));
        nearbyStatus = label("正在准备靠近配对…", 18, PRIMARY, Gravity.START);
        nearbyStatus.setTypeface(Typeface.DEFAULT_BOLD);
        nearbyCard.addView(nearbyStatus);
        nearbyCard.addView(description("打开两台设备的蓝牙，将 iPhone 靠近并选择相同编号。核对两端弹窗中的数字后确认，无需手输配对码。"), matchWithTop(6));
        nearbyPermission = secondaryButton("允许附近设备");
        nearbyPermission.setVisibility(View.GONE);
        nearbyPermission.setOnClickListener(v -> {
            if (Build.VERSION.SDK_INT >= 31 && !hasVoBLEPermissions()) {
                requestPermissions(new String[]{ Manifest.permission.BLUETOOTH_CONNECT,
                        Manifest.permission.BLUETOOTH_ADVERTISE }, NEARBY_PERMISSION_REQUEST);
            }
        });
        nearbyCard.addView(nearbyPermission, matchWithTop(10));
        root.addView(nearbyCard, matchWithTop(16));

        LinearLayout pairingCard = card(SURFACE, 28);
        pairingCard.setOrientation(LinearLayout.VERTICAL);
        pairingCard.setGravity(Gravity.CENTER_HORIZONTAL);
        pairingCard.setPadding(dp(20), dp(24), dp(20), dp(24));
        pairingCard.addView(label("手动输入配对码", 14, MUTED, Gravity.CENTER));
        pairingCodeView = label(
                MainScreenPresentation.formatPairingCode(""), 42, TEXT, Gravity.CENTER);
        pairingCodeView.setTypeface(Typeface.create(Typeface.MONOSPACE, Typeface.BOLD));
        pairingCodeView.setLetterSpacing(0.05f);
        pairingCodeView.setBackground(rounded(BG, 18, BORDER, 1));
        pairingCodeView.setPadding(dp(18), dp(18), dp(18), dp(18));
        pairingCard.addView(pairingCodeView, matchWithTop(18));

        pairingCountdownView = label("正在生成安全密钥…", 14, MUTED, Gravity.CENTER);
        pairingCard.addView(pairingCountdownView, matchWithTop(16));

        pairingStatus = label("正在检查局域网并生成临时密钥…", 15, TEXT, Gravity.CENTER);
        pairingCard.addView(pairingStatus, matchWithTop(10));
        root.addView(pairingCard, matchWithTop(20));

        TextView cancel = secondaryButton("取消配对");
        cancel.setTextColor(DANGER);
        cancel.setOnClickListener(ignored -> {
            stopPairingServer();
            showPage(currentPage);
        });
        root.addView(cancel, matchWithTop(18));

        TextView note = label("临时密钥 · 仅可使用一次", 13, MUTED, Gravity.CENTER);
        note.setCompoundDrawablesWithIntrinsicBounds(android.R.drawable.ic_lock_idle_lock, 0, 0, 0);
        note.setCompoundDrawableTintList(ColorStateList.valueOf(MUTED));
        note.setCompoundDrawablePadding(dp(8));
        root.addView(note, matchWithTop(20));
        return scroll(root);
    }

    private View smsAssistCard() {
        boolean enabled = SmsConfirmationAccessibilityService.isEnabled(this);
        LinearLayout card = card(SURFACE, 20);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        LinearLayout header = row();
        header.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout copy = column(0);
        copy.addView(overline("短信辅助操控"));
        copy.addView(label(enabled ? "已开启 · 小米发送确认弹窗可自动点击" : "未开启 · 仅影响小米发送确认弹窗",
                13, enabled ? PRIMARY : MUTED, Gravity.START), matchWithTop(3));
        header.addView(copy, weighted());
        card.addView(header);
        card.addView(description("仅在 AirSIM 发起系统短信、且小米弹出“是否发送短信”时点击“发送/允许”。不会读取或保存短信内容。"), matchWithTop(6));
        LinearLayout actions = row();
        TextView open = secondaryButton(enabled ? "查看辅助操控设置" : "打开辅助操控权限");
        open.setTextColor(PRIMARY);
        open.setOnClickListener(ignored -> {
            try {
                startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS));
            } catch (RuntimeException error) {
                toast("无法打开辅助操控设置，请在系统设置中手动搜索“辅助功能”");
            }
        });
        TextView logs = secondaryButton("短信日志");
        logs.setOnClickListener(ignored -> {
            activeDebugFilter = "SMS";
            showPage(Page.DEBUG);
        });
        actions.addView(open, weightedWithEnd(6));
        actions.addView(logs, weightedWithStart(4));
        card.addView(actions, matchWithTop(8));
        boolean notificationAccess = SmsNotificationListenerService.isEnabled(this);
        TextView notification = secondaryButton(notificationAccess
                ? "回信通知读取 · 已授权"
                : "开启回信通知读取（小米推荐）");
        notification.setTextColor(notificationAccess ? MUTED : PRIMARY);
        notification.setOnClickListener(ignored -> {
            try {
                startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));
            } catch (RuntimeException error) {
                toast("无法打开通知读取设置，请在系统设置中搜索“通知使用权”");
            }
        });
        card.addView(notification, matchWithTop(6));
        card.addView(description("小米限制非默认短信 App 读取 inbox。开启通知读取后，只转发 com.android.mms 的新短信通知到 iPhone；发送确认仍由上面的辅助操控处理。"), matchWithTop(4));
        return card;
    }

    private LinearLayout debugFilters() {
        HorizontalScrollView scroll = new HorizontalScrollView(this);
        scroll.setHorizontalScrollBarEnabled(false);
        LinearLayout filterRow = row();
        String[] filters = {"全部", "Agent", "SMS", "VoBLE", "VoWLAN", "PCM", "Telecom"};
        for (String filter : filters) {
            boolean selected = filter.equals(activeDebugFilter);
            TextView chip = label(filter, 13, selected ? BG : TEXT, Gravity.CENTER);
            chip.setTypeface(Typeface.DEFAULT, selected ? Typeface.BOLD : Typeface.NORMAL);
            chip.setPadding(dp(16), dp(9), dp(16), dp(9));
            chip.setBackground(rounded(selected ? PRIMARY : SURFACE_HIGH, 18, selected ? PRIMARY : BORDER, 1));
            LinearLayout.LayoutParams chipParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            chipParams.rightMargin = dp(8);
            filterRow.addView(chip, chipParams);
            chip.setOnClickListener(ignored -> {
                activeDebugFilter = filter;
                showPage(Page.DEBUG);
            });
        }
        scroll.addView(filterRow);
        LinearLayout holder = column(0);
        holder.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return holder;
    }

    private View modeSelector() {
        selectedMode = selectedMode == null ? AppConfig.mode(this) : selectedMode;
        if (RuntimeMode.isStandalone(this)) {
            LinearLayout choices = PhoneComponents.pair(this, "iPhone 优先", "两端提醒", false,
                    () -> { setAlertMode(AppConfig.MODE_REMOTE_SILENT); showPage(currentPage); },
                    () -> { setAlertMode(AppConfig.MODE_LOCAL_AND_PUSH); showPage(currentPage); });
            PhoneComponents.select(choices, AppConfig.MODE_LOCAL_AND_PUSH.equals(selectedMode) ? 1 : 0, false);
            return choices;
        }
        LinearLayout segment = row();
        segment.setPadding(dp(3), dp(3), dp(3), dp(3));
        segment.setBackground(rounded(SURFACE_HIGH, 24, BORDER, 1));
        segment.addView(segmentItem("远端静默", AppConfig.MODE_REMOTE_SILENT), weighted());
        segment.addView(segmentItem("本机显示", AppConfig.MODE_LOCAL_AND_PUSH), weighted());
        return segment;
    }

    private TextView segmentItem(String title, String mode) {
        boolean selected = mode.equals(selectedMode);
        TextView item = label(title, 14, selected ? PRIMARY : MUTED, Gravity.CENTER);
        item.setTypeface(Typeface.DEFAULT, selected ? Typeface.BOLD : Typeface.NORMAL);
        item.setPadding(dp(8), dp(12), dp(8), dp(12));
        item.setBackground(rounded(selected ? Color.rgb(19, 70, 61) : Color.TRANSPARENT,
                20, selected ? PRIMARY : Color.TRANSPARENT, 1));
        item.setOnClickListener(ignored -> {
            selectedMode = mode;
            // Persist immediately: previously this only changed a local field and
            // only took effect if the user later found the separate Save button.
            AppConfig.setMode(this, mode);
            if (currentPage == Page.STATUS || currentPage == Page.SETTINGS) showPage(currentPage);
        });
        return item;
    }

    private static final class HealthTile {
        final LinearLayout view;
        final ImageView icon;
        final TextView state;

        HealthTile(LinearLayout view, ImageView icon, TextView state) {
            this.view = view;
            this.icon = icon;
            this.state = state;
        }
    }

    private HealthTile healthTile(String title, String value, int iconResource, boolean healthy) {
        LinearLayout tile = card(SURFACE, 18);
        tile.setOrientation(LinearLayout.HORIZONTAL);
        tile.setGravity(Gravity.CENTER_VERTICAL);
        tile.setPadding(dp(12), dp(15), dp(12), dp(15));
        ImageView icon = icon(iconResource, healthy ? PRIMARY : WARNING, 42);
        icon.setBackground(rounded(healthy ? Color.rgb(17, 66, 57) : Color.rgb(76, 58, 25), 21,
                Color.TRANSPARENT, 0));
        icon.setPadding(dp(10), dp(10), dp(10), dp(10));
        tile.addView(icon, new LinearLayout.LayoutParams(dp(44), dp(44)));
        LinearLayout copy = column(dp(10));
        TextView heading = label(title, 13, TEXT, Gravity.START);
        heading.setSingleLine(true);
        heading.setEllipsize(TextUtils.TruncateAt.END);
        copy.addView(heading);
        TextView state = label(value, 13, healthy ? PRIMARY : WARNING, Gravity.START);
        state.setTypeface(Typeface.DEFAULT_BOLD);
        state.setSingleLine(true);
        state.setEllipsize(TextUtils.TruncateAt.END);
        copy.addView(state, matchWithTop(4));
        tile.addView(copy, weighted());
        return new HealthTile(tile, icon, state);
    }

    private void renderPCMStatus(boolean running) {
        HealthTile tile = pcmHealthTile;
        if (tile == null || currentPage != Page.STATUS) return;
        int color = running ? PRIMARY : WARNING;
        tile.state.setText(running ? "进程运行" : "待启动");
        tile.state.setTextColor(color);
        tile.icon.setImageTintList(ColorStateList.valueOf(color));
        tile.icon.setBackground(rounded(running ? Color.rgb(17, 66, 57) : Color.rgb(76, 58, 25),
                21, Color.TRANSPARENT, 0));
    }

    private View audioCompatibilityCard() {
        LinearLayout panel = card(SURFACE, 18);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(dp(16), dp(14), dp(16), dp(14));
        panel.addView(overline("Agent 自动检测 · 通话流程"));
        LinearLayout modes = row();
        modes.setPadding(dp(3),dp(3),dp(3),dp(3));
        modes.setBackground(rounded(SURFACE_HIGH,24,BORDER,1));
        flowCurrent = flowAction("当前通话", () -> {showPreviousFlow=false;selectedFlowNode=-1;renderAudioCompatibility();});
        flowPrevious = flowAction("上一通", () -> {showPreviousFlow=true;selectedFlowNode=-1;renderAudioCompatibility();});
        modes.addView(flowCurrent,weighted()); modes.addView(flowPrevious,weighted());
        panel.addView(modes,matchWithTop(10));
        audioCompatibilityTitle = label("等待通话",16,TEXT,Gravity.START);
        audioCompatibilityTitle.setTypeface(Typeface.DEFAULT_BOLD);
        panel.addView(audioCompatibilityTitle,matchWithTop(10));
        audioCompatibilityDetails = label("",12,MUTED,Gravity.START);
        panel.addView(audioCompatibilityDetails,matchWithTop(4));
        flowGrid=column(0);
        // Preparation, handshake, parallel down/up paths, then terminal state.
        flowGrid.addView(flowRow(new int[]{0,1,2}),matchWithTop(8));
        flowGrid.addView(label("↓",12,MUTED,Gravity.CENTER));
        flowGrid.addView(flowRow(new int[]{3}));
        LinearLayout branches=row();
        for(int side=0;side<2;side++) {
            LinearLayout branch=column(0);
            branch.addView(label(side==0?"↙ 下行 · 安卓 → 远端":"↘ 上行 · 远端 → 安卓",11,MUTED,Gravity.CENTER),matchWithTop(6));
            branch.addView(flowRow(new int[]{4+side*2}),matchWithTop(4));
            branch.addView(label("↓",12,MUTED,Gravity.CENTER));
            branch.addView(flowRow(new int[]{5+side*2}));
            branches.addView(branch,weighted());
        }
        flowGrid.addView(branches);
        flowGrid.addView(label("↘ 汇合 ↙",12,MUTED,Gravity.CENTER));
        flowGrid.addView(flowRow(new int[]{8}));
        panel.addView(flowGrid);
        flowEvidence=label("点击节点查看证据",12,MUTED,Gravity.START);
        flowEvidence.setTextIsSelectable(true);
        panel.addView(flowEvidence,matchWithTop(10));
        LinearLayout actions=row();
        flowRefresh=flowAction("刷新检测", () -> {
            TextView button=flowRefresh;
            button.setEnabled(false);button.setText("检测中…");
            CallDiagnostics.refresh(this, () -> {
                if(isDestroyed())return;
                button.setEnabled(true);button.setText("刷新检测");
                renderAudioCompatibility();
            });
        });
        actions.addView(flowRefresh,weighted());
        actions.addView(flowAction("导出流程与日志", this::exportDebugLog),weighted());
        panel.addView(actions,matchWithTop(6));
        CallDiagnostics.load(this, () -> {if(!isDestroyed())renderAudioCompatibility();});
        renderAudioCompatibility();
        return panel;
    }

    private TextView flowAction(String title, Runnable action) {
        TextView view=label(title,14,BLUE,Gravity.CENTER);
        view.setMinHeight(dp(48));view.setPadding(dp(6),dp(6),dp(6),dp(6));
        view.setFocusable(true);view.setOnClickListener(ignored -> action.run());
        return view;
    }

    private LinearLayout flowRow(int[] indices) {
        String[] names={"权限", "PCM 桥", "运营商", "媒体握手", "音频采集", "中转发送", "远端接收", "音频注入", "结束留档"};
        LinearLayout row=row();
        for(int index:indices) {
            TextView node=flowAction("N"+(index+1)+" "+names[index]+"\n○ 待检测", () -> {
                selectedFlowNode=index;renderAudioCompatibility();
            });
            node.setTextSize(12);
            node.setBackground(rounded(SURFACE_HIGH,12,BORDER,1));
            LinearLayout.LayoutParams params=weighted();params.setMargins(dp(2),0,dp(2),0);
            flowHeadings[index]=node;row.addView(node,params);
        }
        return row;
    }

    private void renderAudioCompatibility() {
        if (audioCompatibilityTitle == null || audioCompatibilityDetails == null || flowGrid == null) return;
        flowCurrent.setSelected(!showPreviousFlow); flowPrevious.setSelected(showPreviousFlow);
        flowCurrent.setBackground(rounded(showPreviousFlow?Color.TRANSPARENT:Color.rgb(17,66,57),22,Color.TRANSPARENT,0));
        flowPrevious.setBackground(rounded(showPreviousFlow?Color.rgb(17,66,57):Color.TRANSPARENT,22,Color.TRANSPARENT,0));
        var selected=CallDiagnosticFlow.select(CallDiagnostics.snapshots(),showPreviousFlow);
        flowGrid.setVisibility(selected==null?View.GONE:View.VISIBLE);
        flowEvidence.setVisibility(selected==null?View.GONE:View.VISIBLE);
        if(selected!=null) {
            int issues=0,firstIssue=-1;
            for(int i=0;i<selected.nodes().size();i++) {
                var n=selected.nodes().get(i);
                if(n.state()==CallDiagnosticFlow.State.WARNING || n.state()==CallDiagnosticFlow.State.ERROR){issues++;if(firstIssue<0)firstIssue=i;}
            }
            if(renderedFlowSequence!=selected.sequence() || selectedFlowNode<0) {
                selectedFlowNode=firstIssue>=0?firstIssue:3;renderedFlowSequence=selected.sequence();
            }
            String[] names={"权限", "PCM 桥", "运营商", "媒体握手", "音频采集", "中转发送", "远端接收", "音频注入", "结束留档"};
            for(int i=0;i<selected.nodes().size();i++) {
                var n=selected.nodes().get(i);
                int color=switch(n.state()){case OK -> PRIMARY;case WARNING -> WARNING;case ERROR -> DANGER;case RUNNING -> BLUE;default -> MUTED;};
                String state=switch(n.state()){case OK -> "✓ 已观察";case WARNING -> "! 注意";case ERROR -> "× 异常";case RUNNING -> "◉ 检测中";case SKIPPED -> "— 未执行";default -> "○ 待检测";};
                flowHeadings[i].setText(n.id()+" "+names[i]+"\n"+state);
                flowHeadings[i].setContentDescription(n.id()+" "+n.title()+" "+state+"，点击查看证据");
                flowHeadings[i].setTextColor(color);
                flowHeadings[i].setSelected(i==selectedFlowNode);
                flowHeadings[i].setBackground(rounded(SURFACE_HIGH,12,i==selectedFlowNode?BLUE:BORDER,i==selectedFlowNode?2:1));
            }
            var n=selected.nodes().get(selectedFlowNode);
            String detail=n.id()+" · "+n.title()+" · +"+n.changedAt()/1000+" 秒\n"+n.evidence();
            if(!n.previousIssue().isEmpty() && n.state()!=CallDiagnosticFlow.State.WARNING && n.state()!=CallDiagnosticFlow.State.ERROR)
                detail+="\n曾异常："+n.previousIssue();
            if(!detail.contentEquals(flowEvidence.getText()))flowEvidence.setText(detail);
            audioCompatibilityTitle.setText(selected.transport()+" · "+selected.direction()+" · "+(selected.ended()?"已结束":"实时检测"));
            audioCompatibilityTitle.setTextColor(issues>0?WARNING:TEXT);
            audioCompatibilityDetails.setText("#"+selected.sequence()+" · "+selected.elapsed()/1000+" 秒 · "+issues+" 个节点需关注 · 点节点看证据");
            return;
        }
        if(showPreviousFlow) {
            audioCompatibilityTitle.setText("暂无上一通流程");
            audioCompatibilityTitle.setTextColor(MUTED);
            audioCompatibilityDetails.setText("通话结束后会自动留档；刷新不会改写上一通结果。");
        } else {
            var result=AgentAudioCompatibility.evaluate(ShizukuBridgeManager.get(this).freshAudioHealthReport(),false);
            audioCompatibilityTitle.setText("当前无通话 · "+result.title());
            audioCompatibilityTitle.setTextColor(MUTED);
            audioCompatibilityDetails.setText("VoWLAN / VoBLE / 云端 · 来电和呼出自动检测\n"+result.details());
        }
    }

    private LinearLayout pageTitle(String title, String badge) {
        LinearLayout block = column(0);
        TextView heading = label(title, RuntimeMode.isStandalone(this) ? 32 : 30, TEXT, Gravity.START);
        heading.setTypeface(RuntimeMode.isStandalone(this) ? Typeface.create("sans-serif", Typeface.NORMAL) : Typeface.DEFAULT_BOLD);
        heading.setAccessibilityHeading(true);
        block.addView(heading);
        if (badge != null) {
            TextView chip = label(badge, 13, PRIMARY, Gravity.CENTER);
            chip.setTypeface(Typeface.DEFAULT_BOLD);
            chip.setPadding(dp(12), dp(5), dp(12), dp(5));
            chip.setBackground(rounded(Color.rgb(15, 66, 56), 16, Color.TRANSPARENT, 0));
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            params.topMargin = dp(6);
            block.addView(chip, params);
        }
        return block;
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent); setIntent(intent); handleLocalIntent(intent);
    }
    private void handleLocalIntent(Intent intent) {
        if (intent == null || !RuntimeMode.isStandalone(this)) return;
        String page = intent.getStringExtra("local_open_page");
        if ("MESSAGES".equals(page)) showPage(Page.MESSAGES);
        else if ("CALLS".equals(page)) showPage(Page.CALLS);
        Uri data = intent.getData();
        if ((Intent.ACTION_DIAL.equals(intent.getAction()) || Intent.ACTION_VIEW.equals(intent.getAction()))
                && data != null && "tel".equals(data.getScheme())) {
            showPage(Page.CALLS); if (number != null) number.setText(data.getSchemeSpecificPart());
        }
    }

    private boolean placeSystemCall() {
        String value = number == null ? "" : number.getText().toString().trim();
        if (value.isEmpty()) { toast("请输入号码"); return false; }
        if (!dialerRoleHeld()) {
            toast("请先将 AirSIM 设为默认电话应用");
            requestDialerRole();
            return false;
        }
        try {
            getSystemService(TelecomManager.class).placeCall(Uri.parse("tel:" + value),
                    DefaultCallAccount.dialExtras(this));
            return true;
        } catch (RuntimeException error) {
            toast(error.getMessage() == null ? "系统拨号失败" : error.getMessage());
            return false;
        }
    }

    private void chooseDefaultCallAccount() {
        DefaultCallAccount.Snapshot snapshot = DefaultCallAccount.snapshot(this);
        String[] choices = new String[snapshot.accounts().size() + 1];
        choices[0] = "跟随系统默认";
        String key = DefaultCallAccount.selectedKey(this);
        int checked = key.isEmpty() ? 0 : -1;
        for (int i = 0; i < snapshot.accounts().size(); i++) {
            DefaultCallAccount.Account account = snapshot.accounts().get(i);
            choices[i + 1] = account.label() + (account.number().isEmpty() ? "" : "\n" + account.number());
            if (key.equals(account.key())) checked = i + 1;
        }
        new AlertDialog.Builder(this).setTitle("默认通话卡")
                .setSingleChoiceItems(choices, checked, (dialog, which) -> {
                    if (which == 0) DefaultCallAccount.followSystem(this);
                    else DefaultCallAccount.select(this, snapshot.accounts().get(which - 1));
                    dialog.dismiss();
                    showPage(currentPage == Page.CALLS ? Page.CALLS : Page.SETTINGS);
                    toast("已保存默认通话卡");
                }).setNegativeButton("取消", null).show();
    }

    private boolean localPhonePage(){return RuntimeMode.isStandalone(this)&&(currentPage==Page.CALLS||currentPage==Page.MESSAGES);}

    private void continueStartupSetup() {
        if (isFinishing() || isDestroyed() || startupSetupInFlight) return;
        startupSetupPending = true;
        if (!resumed || localPhonePage()) return;
        if (appUpdates.showStartupNotes(this::continueStartupSetup)) return;
        ShizukuBridgeManager shizuku = ShizukuBridgeManager.get(this);
        ShizukuBridgeManager.StartupSnapshot snapshot = shizuku.startupSnapshot();
        ShizukuStartupPolicy.Prompt prompt = shizukuStartupPolicy.inspect(
                snapshot.installed(), snapshot.running(), snapshot.authorized(), true);
        startupSetupInFlight = true;
        startupSetupPending = false;
        if (prompt != ShizukuStartupPolicy.Prompt.NONE) {
            showShizukuStartupPrompt(prompt);
            return;
        }
        switch (DialerRoleSetupPolicy.initial(
                dialerRoleHeld(), shizuku.dialerRoleAutomationAuthorized())) {
            case COMPLETE -> checkAVFEnvironmentAtStartup();
            case SHIZUKU -> attemptPrivilegedDialerRole(false);
            case SYSTEM_ROLE -> requestDialerRole();
            case SETTINGS -> openDefaultAppsSettings();
        }
    }

    private void scheduleStartupSetup() {
        handler.removeCallbacks(startupSetup);
        handler.postDelayed(startupSetup, 500);
    }

    private void showShizukuStartupPrompt(ShizukuStartupPolicy.Prompt prompt) {
        String title;
        String message;
        String action;
        switch (prompt) {
            case INSTALL -> {
                title = "需要安装 Shizuku";
                message = "AirSIM 的通话音频桥需要 Shizuku。当前未检测到安装；安装后请启动服务并授权 AirSIM。"
                        + "\n\n官方下载：\n" + ShizukuBridgeManager.DOWNLOAD_URL;
                action = "下载 Shizuku";
            }
            case START -> {
                title = "Shizuku 尚未运行";
                message = "已安装 Shizuku，但服务尚未启动。请打开 Shizuku，使用无线调试或 Root 启动服务，再返回 AirSIM。"
                        + "\n\n未就绪时，通话音频无法转送到 iPhone。";
                action = "打开 Shizuku";
            }
            case AUTHORIZE -> {
                title = "需要 Shizuku 授权";
                message = "Shizuku 已运行，但 AirSIM 尚未获授权。请允许 AirSIM 使用 Shizuku，以启动通话音频桥。"
                        + "\n\n若此前拒绝过，请在 Shizuku 的「已授权应用」中允许 AirSIM。";
                action = "授权";
            }
            default -> throw new IllegalArgumentException("No Shizuku prompt to present");
        }
        boolean[] awaitingAction = {false};
        shizukuStartupDialog = new AlertDialog.Builder(this).setTitle(title).setMessage(message)
                .setPositiveButton(action, (dialog, which) -> {
                    if (prompt == ShizukuStartupPolicy.Prompt.AUTHORIZE) {
                        awaitingAction[0] = true;
                        attemptPrivilegedDialerRole(true);
                    } else {
                        awaitingAction[0] = openShizukuStartupAction(prompt);
                    }
                })
                .setNegativeButton("稍后", null).create();
        shizukuStartupDialog.setOnDismissListener(dialog -> {
            shizukuStartupDialog = null;
            if (!awaitingAction[0] && !isFinishing() && !isDestroyed()) {
                startupSetupInFlight = false;
                startupSetupPending = true;
                scheduleStartupSetup();
            }
        });
        shizukuStartupDialog.show();
        if (prompt == ShizukuStartupPolicy.Prompt.INSTALL) {
            TextView text = shizukuStartupDialog.findViewById(android.R.id.message);
            if (text != null) {
                // Selectable URL remains usable even if no browser is installed.
                text.setTextIsSelectable(true);
            }
        }
    }

    private boolean openShizukuStartupAction(ShizukuStartupPolicy.Prompt prompt) {
        try {
            Intent intent = prompt == ShizukuStartupPolicy.Prompt.INSTALL
                    ? new Intent(Intent.ACTION_VIEW, Uri.parse(ShizukuBridgeManager.DOWNLOAD_URL))
                    : getPackageManager().getLaunchIntentForPackage(ShizukuBridgeManager.MANAGER_PACKAGE);
            if (intent == null) {
                toast("无法打开 Shizuku，请从官方下载页安装");
                return false;
            }
            // Keep the return callback in this Activity's task, even if the
            // package manager's launch intent originally had NEW_TASK set.
            intent.setFlags(intent.getFlags() & ~Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivityForResult(intent, SHIZUKU_SETUP_REQUEST);
            return true;
        } catch (RuntimeException error) {
            BridgeLog.error("shizuku_startup_action_failed", error);
            toast("无法打开页面，请复制弹窗中的官方下载地址");
            return false;
        }
    }

    private void completeStartupSetup() {
        startupSetupInFlight = false;
        startupSetupPending = false;
        startupSetupCompleted = true;
        handler.post(this::maybeShowCrashReportPrompt);
    }

    private void requestDialerRole() {
        RoleManager manager = getSystemService(RoleManager.class);
        if (manager == null || !manager.isRoleAvailable(RoleManager.ROLE_DIALER)) {
            toast("设备不支持默认拨号器角色");
            continueAfterSystemRoleRequest();
            return;
        }
        try {
            startActivityForResult(manager.createRequestRoleIntent(RoleManager.ROLE_DIALER), ROLE_REQUEST);
        } catch (RuntimeException error) {
            BridgeLog.error("dialer_role_system_request_failed", error);
            continueAfterSystemRoleRequest();
        }
    }

    private void continueAfterSystemRoleRequest() {
        if(localPhonePage()){startupSetupInFlight=false;if(!dialerRoleHeld())toast("未更改默认电话应用，可稍后重新选择");return;}
        ShizukuBridgeManager shizuku = ShizukuBridgeManager.get(this);
        switch (DialerRoleSetupPolicy.afterSystemRequest(
                dialerRoleHeld(), shizuku.dialerRoleAutomationAvailable())) {
            case COMPLETE -> checkAVFEnvironmentAtStartup();
            case SHIZUKU -> attemptPrivilegedDialerRole(true);
            case SETTINGS -> openDefaultAppsSettings();
            case SYSTEM_ROLE -> requestDialerRole();
        }
    }

    private void attemptPrivilegedDialerRole(boolean requestPermission) {
        ShizukuBridgeManager.get(this).ensureDialerRole(requestPermission, (success, detail) -> {
            if (isFinishing() || isDestroyed()) return;
            refreshStatus();
            DialerRoleSetupPolicy.Action next = DialerRoleSetupPolicy.afterPrivilegedAttempt(
                    success && dialerRoleHeld());
            if (next == DialerRoleSetupPolicy.Action.COMPLETE) {
                toast("默认电话角色已由系统启用");
                checkAVFEnvironmentAtStartup();
            } else {
                toast(detail + "，请在默认应用中选择 AirSIM");
                openDefaultAppsSettings();
            }
        });
    }

    private void openDefaultAppsSettings() {
        Intent settings = new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS);
        try {
            startActivityForResult(settings, DEFAULT_APPS_REQUEST);
        } catch (RuntimeException error) {
            BridgeLog.error("default_apps_settings_open_failed", error);
            Intent details = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:" + getPackageName()));
            startActivityForResult(details, DEFAULT_APPS_REQUEST);
        }
    }

    private void localCall(String action) {
        if (!dialerRoleHeld()) {
            toast("当前通话属于其他默认电话应用；请先选择 AirSIM");
            requestDialerRole();
            return;
        }
        String callId = CallRepository.idForAction(action);
        if (callId.isEmpty()) { toast("当前没有可控制的通话"); return; }
        Executors.newSingleThreadExecutor().execute(() -> {
            CallRepository.ActionResult result = CallRepository.execute(
                    MainActivity.this, new AgentCommand(UUID.randomUUID().toString(), action, callId, ""));
            runOnUiThread(() -> toast(result.success ? "Telecom 已确认" : result.error));
        });
    }

    private void refreshAgent() {
        refreshAgent(false);
    }

    private void refreshAgent(boolean showResult) {
        final int generation = ++agentRefreshGeneration;
        agentDetail = "检测中";
        if (showResult) setAgentRefreshMessage("正在请求 " + AppConfig.endpoint(this)
                + " 的 Agent 状态…", MUTED);
        updateVisibleStatus();
        Executors.newSingleThreadExecutor().execute(() -> {
            String address = AppConfig.endpoint(this);
            String path = AppConfig.configured(this) ? "/api/android/status" : "/api/health";
            try {
                boolean paired = AppConfig.configured(this);
                AgentClient client = new AgentClient(this);
                String payload = paired ? client.status() : client.health();
                JSONObject result = new JSONObject(payload);
                boolean healthy = result.optBoolean("ok", false);
                String profile = result.optString("runtime_profile", "未知");
                String detail = paired
                        ? "接口：GET " + path + " · HTTP 200\nAgent：" + address
                                + "\n运行模式：" + profile
                                + " · 待执行命令：" + result.optInt("pending_commands", 0)
                                + "\n最近活动：" + result.optString("last_seen", "未记录")
                        : "接口：GET " + path + " · HTTP 200\nAgent：" + address
                                + "\n版本：" + result.optString("version", "未知")
                                + " · 运行模式：" + profile
                                + "\n控制令牌：尚未配置";
                BridgeLog.info("agent_status_refresh path=" + path + " ok=" + healthy
                        + " profile=" + profile + " endpoint=" + address);
                runOnUiThread(() -> {
                    if (generation != agentRefreshGeneration) return;
                    agentOnline = paired && healthy;
                    agentDetail = healthy
                            ? (paired ? "在线" : "可达 · 尚未配对控制令牌")
                            : "可达 · Agent 报告未就绪";
                    if (showResult) setAgentRefreshMessage(
                            (healthy ? "刷新成功" : "Agent 未就绪") + "\n" + detail,
                            healthy ? PRIMARY : WARNING);
                    updateVisibleStatus();
                });
                try {
                    JSONObject pushStatus = new JSONObject(client.pushStatus());
                    runOnUiThread(() -> {
                        if (generation != agentRefreshGeneration) return;
                        updatePushStatus(pushStatus);
                        updateVisibleStatus();
                    });
                } catch (Exception error) {
                    BridgeLog.error("push_status_refresh_failed endpoint=" + address, error);
                    String pushError = error.getClass().getSimpleName() + " · " + error.getMessage();
                    runOnUiThread(() -> {
                        if (generation != agentRefreshGeneration) return;
                        pushConfigured = false;
                        pushDetail = "状态不可读";
                        cloudRelayConfigured = false;
                        cloudStatusRead = false;
                        cloudLastError = DebugRedactor.sanitize(pushError);
                        pushDiagnostic = "读取 /api/push/status 失败："
                                + DebugRedactor.sanitize(pushError);
                        updateVisibleStatus();
                    });
                }
            } catch (Exception error) {
                BridgeLog.error("agent_status_refresh_failed path=" + path + " endpoint=" + address, error);
                runOnUiThread(() -> {
                    if (generation != agentRefreshGeneration) return;
                    agentOnline = false;
                    agentDetail = "离线 · " + error.getClass().getSimpleName();
                    pushConfigured = false;
                    pushDetail = "Agent 不可达";
                    cloudRelayConfigured = false;
                    cloudStatusRead = false;
                    cloudLastError = RuntimeMode.agentLabel(this) + "不可达";
                    pushDiagnostic = "先恢复" + RuntimeMode.agentLabel(this)
                            + "；当前无法查询 /api/push/status。";
                    if (showResult) setAgentRefreshMessage("刷新失败 · GET " + path
                            + "\nAgent：" + address + "\n原因："
                            + DebugRedactor.sanitize(error.getClass().getSimpleName() + " · "
                                    + String.valueOf(error.getMessage())), DANGER);
                    updateVisibleStatus();
                });
            }
        });
    }

    private void setAgentRefreshMessage(String message, int color) {
        agentRefreshMessage = message;
        agentRefreshColor = color;
        if (agentRefreshResult != null) {
            agentRefreshResult.setText(message);
            agentRefreshResult.setTextColor(color);
        }
    }

    private void updatePushStatus(JSONObject result) {
        boolean enabled = result.optBoolean("cloud_enabled", false);
        boolean calls = result.optBoolean("call_push_ready", false);
        boolean messages = result.optBoolean("message_push_ready", false);
        String relay = result.optString("relay_url", "");
        String lastError = result.optString("last_error", "");
        cloudStatusRead = true;
        customRelay = StandaloneAgentStore.isPrivate(result);
        cloudEnabled = enabled;
        cloudRelayConfigured = enabled && result.optBoolean("configured", false) && !relay.isEmpty();
        cloudLastError = DebugRedactor.sanitize(lastError);
        if (StandaloneAgentStore.isPrivate(result)) {
            pushConfigured = cloudRelayConfigured;
            pushDetail = !enabled ? "自建已暂停" : pushConfigured ? "自建已配置" : "自建未配置";
            pushDiagnostic = "自建 Relay\n" + (relay.isEmpty() ? "未配置" : relay)
                    + "\n安卓连接" + (enabled ? "已开启" : "已暂停")
                    + "\n请在 iPhone 的「云端 Relay」查看前台收取和官方唤醒状态。"
                    + (lastError.isEmpty() ? "" : "\n最近错误 " + cloudLastError);
            return;
        }
        pushConfigured = enabled && calls && messages;
        pushDetail = !enabled ? "云端已关闭" : pushConfigured ? "推送已配置" : "配置不完整";
        pushDiagnostic = "云端开关：" + (enabled ? "开启" : "关闭")
                + "\n来电 Push：" + (calls ? "已配置" : "未就绪")
                + " · 短信 Push：" + (messages ? "已配置" : "未就绪")
                + "\nRelay：" + (relay.isEmpty() ? "未配置" : relay)
                + "\nAPNs 环境：" + result.optString("environment", "未知")
                + " · WAN：" + result.optString("wan_interface", "未检测到")
                + (lastError.isEmpty() ? "" : "\n最近错误：" + DebugRedactor.sanitize(lastError))
                + "\n注意：已配置不等于公网 Relay 已验证可达。";
    }

    private void showFeatureDetails(Feature feature) {
        if (feature != Feature.PUSH) {
            showDiagnostics(feature);
            return;
        }
        RelayPathPanel panel = new RelayPathPanel(this, DIAGNOSTIC_WORKER);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("云端 Relay")
                .setView(panel)
                .setPositiveButton("关闭", null)
                .setNeutralButton("诊断详情", (ignored, which) -> showDiagnostics(feature))
                .setNegativeButton("刷新", null)
                .show();
        if (dialog.getWindow() != null) {
            dialog.getWindow().setBackgroundDrawable(new android.graphics.drawable.InsetDrawable(
                    LocalPhoneUI.shape(this, LocalPhoneUI.bg(this), 28), LocalPhoneUI.dp(this, 12)));
        }
        dialog.getButton(AlertDialog.BUTTON_NEGATIVE).setOnClickListener(
                ignored -> panel.setScenario(RelayPathStatus.Scenario.LIVE));
    }

    private void showDiagnostics(Feature feature) {
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(featureTitle(feature))
                .setMessage(featureDetails(feature, ""))
                .setPositiveButton("关闭", null)
                .setNeutralButton("重新检查", (ignored, which) -> showDiagnostics(feature))
                .create();
        dialog.show();
        if (feature != Feature.AGENT && feature != Feature.PUSH) return;
        DIAGNOSTIC_WORKER.execute(() -> {
            String live;
            try {
                AgentClient client = new AgentClient(this);
                JSONObject result = new JSONObject(feature == Feature.PUSH
                        ? client.pushStatus()
                        : AppConfig.configured(this) ? client.status() : client.health());
                if (feature == Feature.PUSH) {
                    String cloudLogs;
                    try {
                        cloudLogs = cloudAgentLogs(new JSONObject(client.debugSnapshot()));
                    } catch (Exception error) {
                        cloudLogs = "Agent 云端事件读取失败：" + DebugRedactor.sanitize(
                                error.getClass().getSimpleName() + " · " + error.getMessage());
                    }
                    String liveCloudLogs = cloudLogs;
                    runOnUiThread(() -> {
                        updatePushStatus(result);
                        updateVisibleStatus();
                        if (dialog.isShowing()) dialog.setMessage(featureDetails(feature,
                                "实时查询：/api/push/status · HTTP 200\n\nAgent 云端事件（新到旧）\n"
                                        + liveCloudLogs));
                    });
                    return;
                }
                live = "实时查询：" + (AppConfig.configured(this) ? "/api/android/status" : "/api/health")
                        + " · HTTP 200\n返回：ok=" + result.optBoolean("ok", false)
                        + " · runtime_profile=" + result.optString("runtime_profile", "未知")
                        + (AppConfig.configured(this)
                            ? " · pending_commands=" + result.optInt("pending_commands", 0)
                            : " · version=" + result.optString("version", "未知"));
            } catch (Exception error) {
                live = "实时查询失败：" + DebugRedactor.sanitize(
                        error.getClass().getSimpleName() + " · " + error.getMessage());
                BridgeLog.error("feature_diagnostic_failed feature=" + feature, error);
            }
            String outcome = live;
            runOnUiThread(() -> {
                if (dialog.isShowing()) dialog.setMessage(featureDetails(feature, outcome));
            });
        });
    }

    private String cloudAgentLogs(JSONObject snapshot) {
        JSONArray events = snapshot.optJSONArray("events");
        if (events == null) return "Agent 未返回事件列表";
        StringBuilder output = new StringBuilder();
        int count = 0;
        for (int index = events.length() - 1; index >= 0 && count < 10; index--) {
            JSONObject event = events.optJSONObject(index);
            if (event == null) continue;
            String category = event.optString("category", "");
            if (!category.equals("push") && !category.startsWith("cloud")) continue;
            if (output.length() > 0) output.append('\n');
            output.append(DebugRedactor.sanitize(event.optString("timestamp", "")))
                    .append(" · ").append(category)
                    .append(" · ").append(DebugRedactor.sanitize(event.optString("summary", "")));
            String payload = event.optString("payload", "");
            if (!payload.isEmpty()) output.append("\n  ").append(
                    payload.contains("://") ? "[可能包含媒体凭据，链接详情已省略]"
                            : DebugRedactor.sanitize(payload));
            count++;
        }
        return output.length() == 0 ? "暂无 Push / Cloud 事件" : output.toString();
    }

    private String featureTitle(Feature feature) {
        return switch (feature) {
            case VOWLAN -> "VoWLAN 连接详情";
            case AGENT -> RuntimeMode.agentLabel(this) + " 详情";
            case PCM -> "PCM 音频桥详情";
            case PUSH -> "Push / Relay 详情";
            case SHIZUKU -> "权限通道详情";
        };
    }

    private String featureDetails(Feature feature, String live) {
        String log = BridgeLog.read();
        String latestVoWLAN = MainScreenPresentation.latestContaining(log, "vowlan_state");
        String currentVoWLAN = VoWLANGatewayService.currentDiagnosticState();
        String details;
        String[] keywords;
        switch (feature) {
            case VOWLAN -> {
                boolean paired = VoWLANPairingStore.configured(this);
                String address = localVoWLANAddress();
                String pcmBackend = RuntimeMode.isStandalone(this) ? "本机 PCM 端口 7580" : "AVF PCM 端口 7580";
                String reason = !paired ? "尚未与 iPhone 配对"
                        : address.isEmpty() ? "没有可用的同网 Wi-Fi 或三星热点地址"
                        : currentVoWLAN.contains("avf=missing") ? "AVF 虚拟网卡未出现"
                        : currentVoWLAN.contains("agent_ready=false") ? "Agent 未通过 VoWLAN 就绪检查"
                        : currentVoWLAN.contains("pcm_ready=false") ? pcmBackend + "未就绪"
                        : !vowlanReady() ? "VoWLAN 服务尚未完成当前检查：" + currentVoWLAN
                        : "当前检查项满足；仍需实际通话验证";
                details = "配对：" + (paired ? "已保存密钥" : "未配对")
                        + "\n本机局域网：" + (address.isEmpty() ? "未发现" : address)
                        + "\n状态原因：" + reason
                        + "\n当前检查：" + currentVoWLAN
                        + "\n最近检查：" + (latestVoWLAN.isEmpty() ? "无" : latestVoWLAN);
                if (RuntimeMode.isStandalone(this)) {
                    details += "\n" + MainScreenPresentation.connectionModeDetail(
                            vowlanReady(), cloudEnabled, cloudRelayConfigured, cloudLastError);
                }
                keywords = new String[]{"vowlan", "pairing"};
            }
            case AGENT -> {
                boolean standalone = RuntimeMode.isStandalone(this);
                details = "状态：" + agentDetail
                        + (standalone ? "\n运行位置：本 APK 前台服务"
                                : "\n地址：" + AppConfig.endpoint(this)
                                + "\n控制令牌：" + (AppConfig.configured(this) ? "已配置" : "未配置"))
                        + "\n原因：" + (agentOnline ? "最近一次状态检查通过"
                            : standalone ? "检查前台服务、通知权限与系统省电限制"
                            : "检查 AVF Linux 是否运行、地址是否为 :8575，以及控制令牌是否匹配")
                        + "\n" + agentRefreshMessage;
                keywords = new String[]{"agent", "watchdog", "http_request", "avf"};
            }
            case PCM -> {
                String shizuku = ShizukuBridgeManager.get(this).status();
                String pcmBackend = RuntimeMode.isStandalone(this) ? "本机 PCM 端口 7580" : "AVF PCM 端口 7580";
                String reason = !privilegeReady() ? "Root / Shizuku 权限通道尚未连接，PCM 用户服务不可用"
                        : currentVoWLAN.contains("pcm_ready=false") ? pcmBackend + "未响应"
                        : !pcmBridgeRunning() ? "PCM 音频桥进程尚未运行"
                        : "当前检查项满足；仍需实际通话验证双向音频";
                details = "权限通道：" + shizuku + "\n桥状态：" + (pcmBridgeRunning() ? "运行中" : "待启动")
                        + "\n状态原因：" + reason
                        + "\n当前 VoWLAN 检查：" + currentVoWLAN
                        + "\n最近 VoWLAN 检查：" + (latestVoWLAN.isEmpty() ? "无" : latestVoWLAN);
                keywords = new String[]{"pcm", "shizuku", "vowlan_state"};
            }
            case PUSH -> {
                details = "状态：" + pushDetail + "\n" + pushDiagnostic
                        + (RuntimeMode.isStandalone(this)
                            ? "\n云端短信（本次检查）：" + StandaloneAgentService.smsSummary().description()
                                + "\nAPNs 接受推送不代表 iPhone 已收到或解密短信。"
                            : "")
                        + "\n原因：" + (agentOnline ? "请核对开关、Relay 地址、APNs token 与最近错误"
                            : "Agent 不可达时无法确认云端注册或心跳");
                keywords = new String[]{"push", "relay", "pairing"};
            }
            case SHIZUKU -> {
                String shizuku = ShizukuBridgeManager.get(this).status();
                details = "状态：" + shizuku + "\n原因：" + (privilegeReady()
                        ? "权限通道已连接；Root 与 Shizuku 只需一个，是否有声音仍需验证 PCM 路由"
                        : "检查所选 Root / Shizuku 授权与 PCM 用户服务；启动超时可手动重试或切换通道");
                keywords = new String[]{"shizuku", "local_output"};
            }
            default -> throw new IllegalStateException("未知功能");
        }
        String recent = MainScreenPresentation.recentMatchingLogLines(log, 12, keywords);
        return details + (live.isEmpty() ? "" : "\n\n" + live)
                + "\n\n相关日志（新到旧）\n" + recent;
    }

	private void checkAVFEnvironmentAtStartup() {
		if (RuntimeMode.isStandalone(this)) {
			StandaloneAgentService.start(this);
			completeStartupSetup();
			return;
		}
		if (avfStartupPromptShown) { completeStartupSetup(); return; }
		AVFEnvironmentDetector.Snapshot snapshot = AVFEnvironmentDetector.inspect(this);
		boolean agentConfigured = AppConfig.configured(this);
		if (!AVFStartupPolicy.shouldPrompt(snapshot.state(), agentConfigured)) {
            completeStartupSetup();
            return;
        }
		avfStartupPromptShown = true;
		boolean needsInstall = snapshot.state() == AVFStartupPolicy.State.RUNNING && !agentConfigured;
		boolean canLaunch = snapshot.state() == AVFStartupPolicy.State.READY_TO_START;
		AlertDialog dialog = new AlertDialog.Builder(this)
				.setTitle(needsInstall ? "配置 AirSIM AVF Agent" : "需要启动 AVF Linux 环境")
				.setMessage(avfEnvironmentSummary(snapshot)
						+ (needsInstall
						? "\n\n若尚未安装，复制首次安装命令到 Linux Terminal；" +
								"若 Agent 已运行，先执行 sudo airsim-avf-pair 配对并检查 installerd。"
						: "\n\n启动 Linux 后，在 Terminal 中粘贴 AirSIM 一键安装命令。"))
				.setPositiveButton(needsInstall ? "复制首次安装命令"
						: canLaunch ? "启动 Linux Terminal" : "打开开发者选项",
						(ignored, which) -> {
							if (needsInstall) copyAVFInstallCommand();
							else if (canLaunch) openAVFTerminalOrSettings();
							else AVFEnvironmentActions.openDeveloperOptions(this);
						})
				.setNeutralButton(needsInstall ? "打开 Linux Terminal" : "复制安装命令",
						(ignored, which) -> {
							if (needsInstall) openAVFTerminalOrSettings();
							else copyAVFInstallCommand();
						})
				.setNegativeButton("稍后", null)
				.create();
		dialog.setOnDismissListener(ignored -> completeStartupSetup());
		dialog.show();
	}

	private String avfEnvironmentSummary(AVFEnvironmentDetector.Snapshot snapshot) {
		return switch (snapshot.state()) {
			case RUNNING -> "AVF Linux 已启动，可连接 Agent。";
			case READY_TO_START -> "系统已提供 AVF 和 Linux Terminal，但虚拟 Linux 尚未启动。";
			case TERMINAL_DISABLED -> "系统包含 Linux Terminal，但当前被开发者选项停用。";
			case TERMINAL_MISSING -> snapshot.restrictedChinaOEM()
					? "当前国产 ROM 未提供 AOSP Linux Terminal 组件；AirSIM 无法用普通应用权限强制补装或开启。"
					: "系统声明支持 AVF，但未安装 AOSP Linux Terminal 组件。";
			case AVF_UNSUPPORTED -> snapshot.restrictedChinaOEM()
					? "当前国产 ROM 没有向第三方应用公开 AVF Linux 能力，无法由 AirSIM 强制开启。"
					: "当前系统没有公开 AVF 能力，请检查系统版本和厂商支持。";
		};
	}

	private void openAVFTerminalOrSettings() {
		if (!AVFEnvironmentActions.openTerminal(this)) {
			AVFEnvironmentActions.openDeveloperOptions(this);
			toast("未找到可启动的 Linux Terminal，请在开发者选项中启用");
		}
	}

	private void copyAVFInstallCommand() {
		getSystemService(ClipboardManager.class).setPrimaryClip(
				ClipData.newPlainText("AirSIM AVF 一键安装", AVFStartupPolicy.installCommand()));
		toast("AVF 一键安装命令已复制");
	}

	private void refreshInstallerStatus() {
		if (installerStatus == null) return;
		if (!AppConfig.configured(this)) {
			installerStatus.setText("尚未配对控制令牌。先在 AVF Linux Terminal 完成首次签名安装，" +
					"再运行 sudo airsim-avf-pair，将令牌保存到上方配置。" +
					"已有 Agent 但安装服务不可用时，先在 Terminal 检查 airsim-installerd 服务，不要清除 Linux 数据。");
			return;
		}
		Executors.newSingleThreadExecutor().execute(() -> {
			try {
				String value = new AgentReleaseManager(this).status();
				runOnUiThread(() -> {
					if (installerStatus != null) installerStatus.setText("installerd 在线\n" + value);
				});
			} catch (Exception error) {
				runOnUiThread(() -> {
					if (installerStatus != null) installerStatus.setText("installerd 不可用 · " +
							error.getClass().getSimpleName() +
							"。请在 Linux Terminal 检查 sudo systemctl status airsim-installerd；" +
							"不要清除 Linux 数据。");
				});
			}
		});
	}

	private void runAgentMaintenance(String action) {
		if (!AppConfig.configured(this)) {
			if (installerStatus != null) installerStatus.setText(
					"尚未配对。先完成 AVF Linux 首次安装并运行 sudo airsim-avf-pair，" +
					"保存控制令牌后再更新、修复或回滚。");
			return;
		}
		if (installerStatus != null) installerStatus.setText("Agent 操作进行中 · " + action);
		Executors.newSingleThreadExecutor().execute(() -> {
			try {
				AgentReleaseManager manager = new AgentReleaseManager(this);
				String result = switch (action) {
					case "repair" -> manager.repairLatest();
					case "rollback" -> manager.rollback();
					default -> manager.installLatest();
				};
				runOnUiThread(() -> {
					if (installerStatus != null) installerStatus.setText("Agent 操作完成\n" + result);
					toast("AVF Agent 操作完成");
					refreshAgent();
				});
			} catch (Exception error) {
				BridgeLog.error("avf_agent_maintenance_failed action=" + action, error);
				runOnUiThread(() -> {
					if (installerStatus != null) installerStatus.setText("Agent 操作失败 · " + error.getMessage());
					toast("AVF Agent 操作失败");
				});
			}
		});
	}

    private void updateVisibleStatus() {
        if (status != null) status.setText(roleText() + "\nAgent：" + agentDetail);
        if (RuntimeMode.isStandalone(this)) {
            refreshOverview();
            return;
        }
        if (currentPage == Page.STATUS && contentHost != null
                && bottomBar.getVisibility() == View.VISIBLE) showPage(Page.STATUS);
    }

    private void startPairing() {
        if (pairingStatus != null) pairingStatus.setText("正在检查局域网并生成临时密钥…");
        final long generation = pairingGeneration;
        pairingServer = new PairingServer(this, new PairingServer.Listener() {
            @Override public void onStarted(String code, String address, long expiresAtMillis) {
                BridgeLog.info("pairing_started address=" + address + " expires_at=" + expiresAtMillis);
                handler.post(() -> {
                    if (generation != pairingGeneration) return;
                    pairingExpiresAt = expiresAtMillis;
                    if (pairingCodeView != null) pairingCodeView.setText(
                            MainScreenPresentation.formatPairingCode(code));
                    if (pairingStatus != null) {
                        pairingStatus.setText("等待 iPhone 自动发现或手动地址配对…\n" + address);
                        pairingStatus.setTextIsSelectable(true);
                    }
                    startPairingCountdown();
                });
            }

            @Override public void onNearbyAvailable(String sessionID, int port, long expiresAtMillis) {
                handler.post(() -> {
                    if (generation != pairingGeneration) return;
                    nearbyAdvertiser = new NearbyPairingAdvertiser(MainActivity.this, sessionID, port,
                            expiresAtMillis, (active, statusText) -> {
                        if (generation != pairingGeneration || pairingServer == null) return;
                        boolean enabled = active && nearbyPageVisible();
                        pairingServer.setNearbyEnabled(enabled);
                        nearbyStatus.setText(statusText);
                        nearbyStatus.setTextColor(enabled ? PRIMARY : MUTED);
                        if (active && !enabled) nearbyAdvertiser.pause();
                    });
                    refreshNearbyPairing();
                });
            }

            @Override public void onNearbyConfirmation(String digits, java.util.function.Consumer<Boolean> respond) {
                handler.post(() -> {
                    if (generation != pairingGeneration || !nearbyReady() || nearbyDialog != null) {
                        respond.accept(false);
                        return;
                    }
                    confirmNearbyPairing(digits, respond);
                });
            }

            @Override public void onNearbyDismissed() {
                handler.post(() -> {
                    if (generation == pairingGeneration) dismissNearbyDialog();
                });
            }

            @Override public void onNearbyFinished() {
                handler.post(() -> {
                    if (generation != pairingGeneration) return;
                    endNearbyPairing();
                    cancelPairingCountdown();
                    pairingCodeView.setText("--- ---");
                    pairingCountdownView.setText("正在保存配对…");
                });
            }

            @Override public void onSaved(boolean localMode, boolean smsKeySaved, boolean gatewayListening) {
                BridgeLog.info("pairing_completed local=" + localMode + " sms_key=" + smsKeySaved
                        + " gateway_listening=" + gatewayListening);
                handler.post(() -> {
                    if (generation != pairingGeneration) return;
                    cancelPairingCountdown();
                    endNearbyPairing();
                    if (pairingCodeView != null) {
                        pairingCodeView.setText("本机已保存配对");
                        pairingCodeView.setTextSize(28);
                    }
                    if (pairingCountdownView != null) pairingCountdownView.setText("请在 iPhone 上确认配对结果");
                    if (pairingStatus != null) pairingStatus.setText(MainScreenPresentation.pairingSummary(
                            localMode, smsKeySaved, gatewayListening));
                    refreshAgent();
                });
            }

            @Override public void onFailed(String message) {
                BridgeLog.error("pairing_failed", new IllegalStateException(message));
                handler.post(() -> {
                    if (generation != pairingGeneration) return;
                    cancelPairingCountdown();
                    endNearbyPairing();
                    pairingCodeView.setText("--- ---");
                    if (pairingCountdownView != null) pairingCountdownView.setText("配对窗口已关闭");
                    if (pairingStatus != null) pairingStatus.setText("配对失败：" + message);
                });
            }
        });
        pairingServer.start();
    }

    private boolean nearbyPageVisible() {
        return resumed && !isFinishing() && !isDestroyed() && nearbyCard != null && nearbyCard.isShown()
                && (hasWindowFocus() || (nearbyDialog != null && nearbyDialog.isShowing()))
                && !VoWLANGatewayService.busyForPairing() && hasVoBLEPermissions();
    }

    private boolean nearbyReady() {
        return nearbyAdvertiser != null && nearbyAdvertiser.isActive() && nearbyPageVisible();
    }

    private void refreshNearbyPairing() {
        if (nearbyAdvertiser == null) return;
        nearbyPermission.setVisibility(hasVoBLEPermissions() ? View.GONE : View.VISIBLE);
        if (nearbyPageVisible()) {
            nearbyAdvertiser.refresh();
            return;
        }
        pauseNearbyPairing();
        nearbyStatus.setText(!hasVoBLEPermissions() ? "靠近配对需要附近设备权限"
                : VoWLANGatewayService.busyForPairing() ? "通话结束后可靠近配对" : "靠近配对已暂停");
        nearbyStatus.setTextColor(MUTED);
    }

    private void confirmNearbyPairing(String digits, java.util.function.Consumer<Boolean> respond) {
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("确认与附近的 iPhone 配对？")
                .setMessage("请核对 iPhone 上的数字\n\n" + MainScreenPresentation.formatPairingCode(digits)
                        + "\n\n配对后该设备可使用本机通话和短信。数字不一致或并非你发起的请求，请拒绝。")
                .setNegativeButton("拒绝", null)
                .setPositiveButton("数字一致，配对", (d, which) -> {
                    if (nearbyDialog != d) return;
                    boolean approved = nearbyReady() && nearbyDialog.getWindow().getDecorView().hasWindowFocus();
                    nearbyDialog = null;
                    respond.accept(approved);
                }).create();
        dialog.setOnDismissListener(d -> {
            if (nearbyDialog == d) {
                nearbyDialog = null;
                respond.accept(false);
            }
        });
        nearbyDialog = dialog;
        dialog.show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setFilterTouchesWhenObscured(true);
        dialog.getWindow().getDecorView().getViewTreeObserver().addOnWindowFocusChangeListener(focused -> {
            if (!focused && nearbyDialog == dialog && dialog.isShowing()) pauseNearbyPairing();
        });
    }

    private void dismissNearbyDialog() {
        AlertDialog dialog = nearbyDialog;
        nearbyDialog = null;
        if (dialog != null) dialog.dismiss();
    }

    private void pauseNearbyPairing() {
        if (nearbyAdvertiser != null) nearbyAdvertiser.pause();
        dismissNearbyDialog();
    }

    private void endNearbyPairing() {
        pauseNearbyPairing();
        nearbyAdvertiser = null;
        if (nearbyCard != null) nearbyCard.setVisibility(View.GONE);
    }

    private void startPairingCountdown() {
        cancelPairingCountdown();
        long remaining = Math.max(0, pairingExpiresAt - System.currentTimeMillis());
        pairingCountdown = new CountDownTimer(remaining, 1_000) {
            @Override public void onTick(long millisUntilFinished) {
                refreshNearbyPairing();
                long seconds = millisUntilFinished / 1_000;
                if (pairingCountdownView != null) pairingCountdownView.setText(
                        String.format(java.util.Locale.CHINA, "%02d:%02d 后失效", seconds / 60, seconds % 60));
            }

            @Override public void onFinish() {
                endNearbyPairing();
                pairingCodeView.setText("--- ---");
                if (pairingCountdownView != null) pairingCountdownView.setText("配对窗口已失效");
            }
        }.start();
    }

    private void cancelPairingCountdown() {
        if (pairingCountdown != null) pairingCountdown.cancel();
        pairingCountdown = null;
    }

    private void stopPairingServer() {
        pairingGeneration++;
        cancelPairingCountdown();
        endNearbyPairing();
        PairingServer active = pairingServer;
        pairingServer = null;
        if (active != null) {
            try { active.close(); }
            catch (Exception error) { BridgeLog.error("pairing_close", error); }
        }
    }

    private void refreshStatus() {
        refreshShizukuStatus();
    }

    private EditText portField(String hint, int value) {
        EditText input = new EditText(this);
        input.setText(value <= 0 && hint.contains("0 = 自动") ? "0" : Integer.toString(value));
        input.setHint(hint);
        input.setTextColor(TEXT);
        input.setHintTextColor(MUTED);
        input.setInputType(InputType.TYPE_CLASS_NUMBER);
        return input;
    }

    /** Returns the port, or -1 when the text is not a usable port. */
    private static int parsePort(EditText input, int fallback) {
        String text = input.getText().toString().trim();
        if (text.isEmpty()) return fallback;
        if (text.length() > 5 || !text.chars().allMatch(Character::isDigit)) return -1;
        int value = Integer.parseInt(text);
        return NetworkSettings.isUsablePort(value) ? value : -1;
    }

    private void addAudioCompatibilitySettings(LinearLayout card) {
        var settings = new AudioCompatibilitySettings(this);
        Switch adaptive = new Switch(this);
        adaptive.setText("自动选择通话音频路径");
        adaptive.setTextColor(TEXT);
        adaptive.setMinHeight(dp(48));
        adaptive.setChecked(settings.enabled());
        card.addView(adaptive, matchWithTop(10));
        TextView summary = description(settings.summary());
        TextView manage = secondaryButton("通话反馈与适配记忆");
        Runnable refresh = () -> {
            summary.setText(settings.summary());
            manage.setEnabled(settings.hasLast());
            manage.setVisibility(settings.hasLast() ? View.VISIBLE : View.GONE);
        };
        refresh.run();
        adaptive.setOnCheckedChangeListener((button, enabled) -> {
            if (enabled == settings.enabled()) return;
            if (!CallRepository.callIDs().isEmpty()) {
                button.setChecked(settings.enabled());
                toast("请在通话结束后切换音频路径");
                return;
            }
            settings.enabled(enabled);
            refresh.run();
        });
        manage.setOnClickListener(view -> {
            if (!CallRepository.callIDs().isEmpty()) {
                toast("通话结束后可提交听感反馈或清除记忆");
                return;
            }
            new AlertDialog.Builder(this).setTitle("本机音频适配")
                .setMessage(settings.summary() + "\n\n只保留本机音频路径。听感反馈会调整下一通的选择顺序，不会上传或保存语音。")
                .setPositiveButton("双向正常", (dialog, which) -> {
                    if (!CallRepository.callIDs().isEmpty()) return;
                    settings.feedback(true);
                    refresh.run();
                })
                .setNegativeButton("对方听不到", (dialog, which) -> {
                    if (!CallRepository.callIDs().isEmpty()) return;
                    settings.feedback(false);
                    refresh.run();
                })
                .setNeutralButton("清除记忆", (dialog, which) -> {
                    if (!CallRepository.callIDs().isEmpty()) return;
                    settings.reset();
                    refresh.run();
                    toast("已清除 Shizuku 和 Root 的音频适配记忆");
                }).show();
        });
        card.addView(summary, matchWithTop(2));
        card.addView(manage, matchWithTop(4));
    }

    private Runnable addMixedUplinkSetting(LinearLayout card, RadioGroup volumeChoices, TextView explanation) {
        if (!AppConfig.supportsMixedUplink(this)) return () -> {};
        Switch mixed = new Switch(this);
        mixed.setText("兼容上行（实验）");
        mixed.setMinHeight(dp(48));
        card.addView(mixed, matchWithTop(4));
        card.addView(description("需先开启虚拟免提。接通后使用系统重定向接收、普通电话通道发送，并尝试静音安卓麦克风、听筒和扬声器。"
                + "部分机型仍可能出声或单向无声，请先双向听测，异常时挂断并关闭此项。"), matchWithTop(2));
        Runnable refresh = () -> {
            boolean active = AppConfig.handsfreeRoute(this) == HandsfreeHello.Route.MIXED;
            mixed.setEnabled(AppConfig.virtualHandsfree(this));
            mixed.setTextColor(mixed.isEnabled() ? TEXT : MUTED);
            mixed.setChecked(active);
            for (int i = 0; i < volumeChoices.getChildCount(); i++)
                volumeChoices.getChildAt(i).setEnabled(!active);
            volumeChoices.setAlpha(active ? 0.5f : 1f);
            explanation.setText(callAudioVolumeExplanation());
        };
        refresh.run();
        mixed.setOnCheckedChangeListener((button, enabled) -> {
            if (enabled == (AppConfig.handsfreeRoute(this) == HandsfreeHello.Route.MIXED)) return;
            if (!CallRepository.callIDs().isEmpty()) {
                refresh.run();
                toast("请在通话结束后切换兼容上行");
                return;
            }
            AppConfig.mixedUplink(this, enabled);
            refresh.run();
            ShizukuBridgeManager.get(this).refreshCallAudioVolumePolicy();
            AirSIMInCallService.refreshAudioPolicy();
            toast(enabled ? "下次远端通话将尝试兼容上行" : "已恢复原音量设置和系统重定向");
        });
        return refresh;
    }

    private String callAudioVolumeExplanation() {
        if (AppConfig.handsfreeRoute(this) == HandsfreeHello.Route.MIXED)
            return "兼容上行已开启。关闭后会恢复上方音量设置。";
        String policy = AppConfig.callAudioVolumePolicy(this);
        if ("vendor_rx".equals(policy)) {
            var family = VendorCallMute.detect(Build.MANUFACTURER, Build.VERSION.SDK_INT >= 31 ? Build.SOC_MANUFACTURER : "",
                    Build.HARDWARE, Build.BOARD);
            String chip = switch (family) {
                case MTK -> "联发科";
                case EXYNOS -> "三星 Exynos";
                case SAMSUNG_QCOM -> "三星高通";
                case QCOM -> "高通（要求参数可回读）";
                case UNKNOWN -> "未识别芯片，将降低本机音量";
            };
            return chip + "。仅在远端接管且电话已接通后尝试静音听筒和扬声器，保留麦克风与上行。"
                    + "不支持时尝试最低非零音量。部分系统无法回读，仍可能出声，请先实测。";
        }
        if ("minimum_with_mic_mute".equals(policy))
            return "远端接管通话后，将安卓通话音量降至最低非零档并静音本机麦克风。通话结束后自动恢复。若对方听不到你说话，请切回「自动适配」。";
        boolean preserve = "preserve_volume".equals(policy);
        String auto = "auto".equals(AppConfig.callAudioVolumeSelection(this))
                ? "自动适配时，Google Pixel 6 保留通话音量，其他设备使用最低非零档。\n" : "";
        return auto + (preserve
                ? "当前保留安卓通话音量：通话中可用安卓音量键调到清晰档位，看门狗不会调低，挂断后保留你的调整。若音量已很低，请手动调高。\n此音频桥尚不能独立降低本机输出并保证采集音量，安卓本机可能发声或漏音。"
                : "当前会将安卓通话音量维持在最低非零档，结束后恢复。若 iPhone 声音过小，选择“保留通话音量”。\n本机低音量不代表绝对静音；无法保证降低本机声音不影响远端采集。");
    }

    private void refreshShizukuStatus() {
        if (shizukuStatus != null) shizukuStatus.setText(ShizukuBridgeManager.get(this).status());
        if (privilegeChannelGroup == null) return;
        PrivilegeChannelPreference.Channel selected = PrivilegeChannelPreference.get(this);
        for (java.util.Map.Entry<Integer, PrivilegeChannelPreference.Channel> entry
                : privilegeChannelIDs.entrySet()) {
            if (entry.getValue() != selected) continue;
            int id = entry.getKey();
            if (privilegeChannelGroup.getCheckedRadioButtonId() != id) {
                updatingPrivilegeChannel = true;
                privilegeChannelGroup.check(id);
                updatingPrivilegeChannel = false;
            }
            return;
        }
    }

    private void refreshDebugLog() {
        if (debugRows == null) return;
        String log = BridgeLog.read();
        if (log.equals(lastRenderedDebugLog) && activeDebugFilter.equals(lastRenderedDebugFilter)) return;
        lastRenderedDebugLog = log;
        lastRenderedDebugFilter = activeDebugFilter;
        debugRows.removeAllViews();
        String visible = MainScreenPresentation.recentLogLines(
                log, activeDebugFilter, 60);
        if (visible.startsWith("暂无") || visible.startsWith("此分类")) {
            TextView empty = description(visible);
            empty.setGravity(Gravity.CENTER);
            empty.setPadding(dp(8), dp(28), dp(8), dp(28));
            debugRows.addView(empty);
            return;
        }
        String[] lines = visible.split("\\R");
        for (int index = 0; index < lines.length; index++) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.TOP);
            row.setPadding(dp(2), dp(6), dp(2), dp(6));

            View dot = new View(this);
            dot.setBackground(rounded(MainScreenPresentation.isErrorLog(lines[index]) ? DANGER : PRIMARY,
                    4, Color.TRANSPARENT, 0));
            LinearLayout.LayoutParams dotParams = new LinearLayout.LayoutParams(dp(7), dp(7));
            dotParams.topMargin = dp(5);
            row.addView(dot, dotParams);

            LinearLayout copy = column(dp(9));
            TextView metadata = label(MainScreenPresentation.logMetadata(lines[index]),
                    10, MUTED, Gravity.START);
            copy.addView(metadata);
            TextView title = label(MainScreenPresentation.activitySummary(lines[index]),
                    13, TEXT, Gravity.START);
            title.setTypeface(Typeface.DEFAULT_BOLD);
            copy.addView(title, matchWithTop(1));
            TextView detail = label(MainScreenPresentation.eventBody(lines[index]),
                    11, MUTED, Gravity.START);
            detail.setTypeface(Typeface.MONOSPACE);
            copy.addView(detail, matchWithTop(1));
            row.addView(copy, weighted());
            debugRows.addView(row);

            if (index < lines.length - 1) {
                View divider = new View(this);
                divider.setBackgroundColor(BORDER);
                LinearLayout.LayoutParams dividerParams = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
                dividerParams.leftMargin = dp(18);
                debugRows.addView(divider, dividerParams);
            }
        }
    }

    private void copyDebugLog() {
        try {
            String value = BridgeLog.read();
            getSystemService(ClipboardManager.class).setPrimaryClip(
                    ClipData.newPlainText("AirSIM Debug Log", DiagnosticExportFiles.clipboardText(value)));
            toast(value.length() > 32 * 1024 ? "已复制最近日志；完整日志请使用导出诊断" : "日志已复制");
        } catch (RuntimeException error) {
            BridgeLog.error("debug_copy_failed", error);
            toast("复制失败，请使用导出诊断分享日志文件");
        }
    }

    private void exportDebugLog() {
        DIAGNOSTIC_WORKER.execute(() -> {
            String payload=CallDiagnostics.export(this)+"\n\n"+BridgeLog.read();
            runOnUiThread(() -> {
                if(!isFinishing()&&!isDestroyed())shareDiagnosticFile("AirSIM 通话流程与诊断", "导出流程与诊断日志", payload);
            });
        });
    }

    private void shareCrashReport() {
        String payload = CrashReportSharePayload.compose(
                CrashReportStore.read(getFilesDir()), BridgeLog.read());
        if (payload.isBlank()) { toast("暂无闪退报告"); return; }
        shareDiagnosticFile("AirSIM Android 闪退报告", "发送闪退报告", payload);
    }

    private void shareDiagnosticFile(String subject, String chooser, String payload) {
        try {
            DiagnosticExportProvider.share(this, subject, chooser, payload);
        } catch (Exception error) {
            BridgeLog.error("diagnostic_export_failed", error);
            toast("无法打开系统分享，请稍后重试；诊断日志仍保存在本机");
        }
    }

	private void maybeShowCrashReportPrompt() {
		if (!resumed || startupSetupInFlight || isFinishing() || isDestroyed()) return;
        if (crashPromptShown || !CrashReportStore.hasReport(getFilesDir())) {
            appUpdates.foreground();
            return;
        }
		crashPromptShown = true;
		new AlertDialog.Builder(this)
				.setTitle("检测到上次闪退")
				.setMessage("AirSIM 已在本机保存脱敏报告。不会自动上传，是否现在发送给开发者？")
				.setPositiveButton("发送", (ignored, which) -> shareCrashReport())
				.setNeutralButton("查看", (ignored, which) -> openDebugTools(true))
				.setNegativeButton("稍后", null)
				.setOnDismissListener(ignored -> appUpdates.foreground())
				.show();
	}

    private void saveConfiguration() {
        try {
            if (RuntimeMode.isStandalone(this)) {
                AppConfig.save(this, "", "", selectedMode);
            } else {
                AppConfig.save(this, endpoint.getText().toString(), token.getText().toString(), selectedMode);
            }
            AgentWatchdogService.start(this);
            toast(RuntimeMode.isStandalone(this)
                    ? "模式已保存，内置 Agent 正在启动" : "配置已保存，守护服务正在启动");
            refreshAgent();
        } catch (IllegalArgumentException error) {
            toast(error.getMessage());
        }
    }

    private String roleText() {
        return "默认电话角色：" + (dialerRoleHeld() ? "已启用" : "未启用");
    }

    private boolean dialerRoleHeld() {
        RoleManager manager = getSystemService(RoleManager.class);
        return manager != null && manager.isRoleAvailable(RoleManager.ROLE_DIALER)
                && manager.isRoleHeld(RoleManager.ROLE_DIALER);
    }

    private String vowlanNetworkLine() {
        String host = localVoWLANAddress();
        return host.isEmpty() ? "同一 Wi‑Fi / 手机热点" : "局域网 · " + host;
    }

    private boolean vowlanReady() {
        return vowlanReady(dialerRoleHeld(), VoWLANPairingStore.configured(this));
    }

    private boolean vowlanReady(boolean dialer, boolean paired) {
        String state = VoWLANGatewayService.currentDiagnosticState();
        return (!RuntimeMode.isStandalone(this) || pcmBridgeRunning())
                && dialer && paired && !VoWLANGatewayService.localListeners().isEmpty()
                && state.contains("paired=true") && state.contains("agent_ready=true")
                && state.contains("pcm_ready=true") && state.contains("dialer_role=true")
                && !state.contains("avf=missing");
    }

    private String localVoWLANAddress() {
        String live = VoWLANGatewayService.localListeners();
        if (!live.isEmpty()) return live;
        try {
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            while (interfaces.hasMoreElements()) {
                NetworkInterface item = interfaces.nextElement();
                if (!item.isUp() || item.isLoopback()) continue;
                Enumeration<InetAddress> addresses = item.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address
                            && VoWLANNetworkPolicy.isVoWLANInterface(item.getName(), address.getHostAddress())) {
                        return address.getHostAddress();
                    }
                }
            }
        } catch (Exception ignored) {}
        return "";
    }

    private void refreshCloudSMSStatus() {
        if (cloudSMSStatus == null) return;
        var summary = StandaloneAgentService.smsSummary();
        if (summary.equals(cloudSMSStatus.getTag())) return;
        cloudSMSStatus.setTag(summary);
        boolean visible = summary.result() != CloudSMSStatus.Result.NONE;
        cloudSMSStatus.setVisibility(visible ? View.VISIBLE : View.GONE);
        cloudSMSStatus.setText(visible ? "云端短信 · " + summary.description() : "");
        if (visible) {
            cloudSMSStatus.setTextColor(summary.retrying() > 0 || summary.result() == CloudSMSStatus.Result.REJECTED
                    ? WARNING : MUTED);
        }
    }

    private void refreshPrivilegeTile() {
        if (privilegeHealthTile == null) return;
        ShizukuBridgeManager manager = ShizukuBridgeManager.get(this);
        boolean ready = manager.privilegeConnected();
        privilegeHealthTile.state.setText(ready ? manager.activePrivilegeLabel() + " 已连接" : "待连接");
        privilegeHealthTile.state.setTextColor(ready ? PRIMARY : WARNING);
        privilegeHealthTile.icon.setImageTintList(ColorStateList.valueOf(ready ? PRIMARY : WARNING));
    }

    private boolean privilegeReady() {
        return ShizukuBridgeManager.get(this).privilegeConnected();
    }

    private boolean pcmBridgeRunning() {
        return ShizukuBridgeManager.get(this).bridgeRunning();
    }

    private String latestActivity() {
        String line = MainScreenPresentation.recentLogLines(BridgeLog.read(), "", 1);
        return "暂无 Debug 日志".equals(line)
                ? "等待连接活动"
                : "刚刚 · " + MainScreenPresentation.activitySummary(line);
    }

    private LinearLayout pageRoot() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(18), dp(20), dp(18), dp(30));
        root.setBackgroundColor(BG);
        return root;
    }

    private ScrollView scroll(View content) {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setClipToPadding(false);
        scroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
        scroll.addView(content, new ScrollView.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return scroll;
    }

    private LinearLayout card(int color, int radius) {
        LinearLayout card = new LinearLayout(this);
        card.setBackground(rounded(color, RuntimeMode.isStandalone(this) ? 24 : radius, BORDER, RuntimeMode.isStandalone(this) ? 0 : 1));
        return card;
    }

    private LinearLayout row() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        return row;
    }

    private LinearLayout column(int startPadding) {
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        if (startPadding > 0) column.setPadding(startPadding, 0, 0, 0);
        return column;
    }

    private TextView sectionTitle(String value) {
        TextView title = label(value, 18, TEXT, Gravity.START);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        return title;
    }

    private TextView overline(String value) {
        TextView text = label(value, 12, MUTED, Gravity.START);
        text.setLetterSpacing(0.04f);
        return text;
    }

    private TextView description(String value) {
        TextView text = label(value, 13, MUTED, Gravity.START);
        text.setLineSpacing(dp(2), 1f);
        return text;
    }

    private TextView label(String value, int sp, int color, int gravity) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(sp);
        view.setTextColor(color);
        view.setGravity(gravity);
        view.setFontFeatureSettings("kern");
        return view;
    }

    private EditText input(String hint, int type) {
        EditText view = new EditText(this);
        view.setHint(hint);
        view.setHintTextColor(MUTED);
        view.setTextColor(TEXT);
        view.setTextSize(15);
        view.setInputType(type);
        view.setSingleLine(true);
        view.setPadding(dp(14), dp(11), dp(14), dp(11));
        view.setBackground(rounded(SURFACE_HIGH, 15, BORDER, 1));
        return view;
    }

    private TextView primaryButton(String title, int color) {
        TextView button = label(title, 16, RuntimeMode.isStandalone(this) ? LocalPhoneUI.onAccent(this) : Color.WHITE, Gravity.CENTER);
        button.setTypeface(Typeface.DEFAULT_BOLD);
        button.setMinHeight(dp(54));
        button.setPadding(dp(16), dp(13), dp(16), dp(13));
        button.setBackground(RuntimeMode.isStandalone(this) ? LocalPhoneUI.ripple(this, color, 28) : rounded(color, 20, color, 1));
        button.setClickable(true);
        button.setFocusable(true);
        return button;
    }

    private TextView secondaryButton(String title) {
        TextView button = label(title, 14, TEXT, Gravity.CENTER);
        button.setTypeface(Typeface.DEFAULT_BOLD);
        button.setMinHeight(dp(50));
        button.setPadding(dp(12), dp(12), dp(12), dp(12));
        button.setBackground(RuntimeMode.isStandalone(this) ? LocalPhoneUI.ripple(this, SURFACE_HIGH, 24) : rounded(SURFACE_HIGH, 18, BORDER, 1));
        button.setClickable(true);
        button.setFocusable(true);
        return button;
    }

    private ImageView icon(int resource, int tint, int contentSize) {
        ImageView view = new ImageView(this);
        view.setImageResource(resource);
        view.setImageTintList(ColorStateList.valueOf(tint));
        view.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
        view.setMinimumWidth(dp(contentSize));
        view.setMinimumHeight(dp(contentSize));
        return view;
    }

    private GradientDrawable rounded(int color, int radius, int strokeColor, int strokeWidth) {
        GradientDrawable drawable = new GradientDrawable();
        if (RuntimeMode.isStandalone(this) && !LocalPhoneUI.dark(this) &&
                (color == Color.rgb(20,80,73) || color == Color.rgb(19,70,61) || color == Color.rgb(17,66,57)
                || color == Color.rgb(15,66,56) || color == Color.rgb(76,58,25) || color == Color.rgb(57,31,36)
                || color == Color.rgb(20,32,45))) color = LocalPhoneUI.container(this);
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radius));
        if (strokeWidth > 0 && strokeColor != Color.TRANSPARENT) {
            drawable.setStroke(dp(strokeWidth), strokeColor);
        }
        return drawable;
    }

    private LinearLayout.LayoutParams weighted() {
        return new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
    }

    private LinearLayout.LayoutParams weightedWithStart(int start) {
        LinearLayout.LayoutParams params = weighted();
        params.leftMargin = dp(start);
        return params;
    }

    private LinearLayout.LayoutParams weightedWithEnd(int end) {
        LinearLayout.LayoutParams params = weighted();
        params.rightMargin = dp(end);
        return params;
    }

    private LinearLayout.LayoutParams matchWithTop(int top) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        params.topMargin = dp(top);
        return params;
    }

    private int dp(float value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private void toast(String message) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show();
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == DIAGNOSTIC_TXT_REQUEST) {
            if (result == RESULT_OK && data != null && data.getData() != null) {
                Uri destination = data.getData();
                DIAGNOSTIC_WORKER.execute(() -> {
                    try (java.io.OutputStream output = getContentResolver().openOutputStream(destination, "wt")) {
                        if (output == null) throw new java.io.IOException("document unavailable");
                        String report = AudioWatchdogReport.compose(AppInformation.version(this), Build.VERSION.SDK_INT,
                                Build.MANUFACTURER, Build.MODEL, BridgeLog.read());
                        output.write(report.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                        runOnUiThread(() -> toast("Watchdog TXT 已保存"));
                    } catch (Exception error) {
                        runOnUiThread(() -> toast("保存 TXT 失败，请重试或使用复制日志"));
                    }
                });
            }
            return;
        }
        refreshStatus();
        if (request == ROLE_REQUEST) {
            continueAfterSystemRoleRequest();
        } else if (request == DEFAULT_APPS_REQUEST) {
            if (dialerRoleHeld()) checkAVFEnvironmentAtStartup();
            else {
                toast("AirSIM 仍未获得默认电话角色");
                completeStartupSetup();
            }
        } else if (request == SHIZUKU_SETUP_REQUEST) {
            startupSetupInFlight = false;
            startupSetupPending = true;
            scheduleStartupSetup();
        }
    }

    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) refreshNearbyPairing();
        else if (nearbyDialog == null) pauseNearbyPairing();
    }

    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        refreshNearbyPairing();
        if (localPhonePanel != null) localPhonePanel.resume();
        if (hasVoBLEPermissions()) {
            com.airsim.phonecontrol.voble.VoBLEGatewayService.start(this);
        }
        if (startupSetupPending) scheduleStartupSetup();
        if (currentPage == Page.SETTINGS && bottomBar.getVisibility() == View.VISIBLE) showPage(Page.SETTINGS);
        if (callFlow != null) handler.post(flowTick);
        if (debugRows != null && realtimeLogging) handler.post(debugRefresh);
        if ((currentPage == Page.STATUS || currentPage == Page.SETTINGS) && pcmStatusPoller != null) pcmStatusPoller.start();
        if (voBLEAuthenticationVisible) handler.post(voBLEAuthenticationRefresh);
        refreshShizukuStatus();
		startSMSInboxBaselineIfAuthorized();
        if (startupSetupCompleted && !startupSetupPending && !startupSetupInFlight) {
            handler.post(this::maybeShowCrashReportPrompt);
        }
    }

    @Override protected void onPause() {
        resumed = false;
        handler.removeCallbacks(flowTick);
        handler.removeCallbacks(debugRefresh);
        pauseNearbyPairing();
        if (localPhonePanel != null) localPhonePanel.pause();
        if (appUpdates != null) appUpdates.pause();
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        super.onPause();
    }

    @Override public void onBackPressed() {
        if (bottomBar != null && bottomBar.getVisibility() == View.GONE) {
            stopPairingServer();
            showPage(currentPage);
            return;
        }
        if (currentPage == Page.SETTINGS && settingsGroup != null) {
            openSettings(null);
            return;
        }
        if (currentPage == Page.DEBUG && debugTools) {
            openDebugTools(false);
            return;
        }
        if (currentPage != Page.STATUS) {
            showPage(Page.STATUS);
            return;
        }
        super.onBackPressed();
    }

    @Override protected void onDestroy() {
        if (callFlow != null) callFlow.close();
        handler.removeCallbacks(flowTick);
        if (localPhonePanel != null) localPhonePanel.close();
        if (appUpdates != null) appUpdates.destroy();
        handler.removeCallbacks(startupSetup);
        if (shizukuStartupDialog != null) {
            shizukuStartupDialog.setOnDismissListener(null);
            shizukuStartupDialog.dismiss();
        }
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        handler.removeCallbacks(debugRefresh);
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        stopPairingServer();
        super.onDestroy();
    }

    @Override protected void onSaveInstanceState(Bundle outState) {
        outState.putString("local_page", currentPage.name());
        if (settingsGroup != null) outState.putString("settings_group", settingsGroup.name());
        outState.putBoolean("debug_tools", debugTools);
        outState.putString("local_dial_draft", number == null ? localDialDraft : number.getText().toString());
        outState.putBoolean(SHIZUKU_STARTUP_CHECKED, shizukuStartupPolicy.checked());
        super.onSaveInstanceState(outState);
    }
}
