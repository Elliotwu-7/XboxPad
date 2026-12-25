package site.lynkco.xboxpad.z10.ui

import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.GridLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.appcompat.widget.SwitchCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import site.lynkco.xboxpad.z10.input.GamepadController
import site.lynkco.xboxpad.z10.model.AppSettings
import site.lynkco.xboxpad.z10.model.AuthTokenUtils
import site.lynkco.xboxpad.z10.model.CloudGame
import site.lynkco.xboxpad.z10.model.CloudRegionPresets
import site.lynkco.xboxpad.z10.model.ConnectedGamepadInfo
import site.lynkco.xboxpad.z10.model.NetworkStackMode
import site.lynkco.xboxpad.z10.model.RelayNodeProbe
import site.lynkco.xboxpad.z10.model.StreamResolution
import site.lynkco.xboxpad.z10.model.XboxConsole
import site.lynkco.xboxpad.z10.nativebridge.XboxPadNative
import site.lynkco.xboxpad.z10.services.CoverImageCache
import site.lynkco.xboxpad.z10.services.DrivingRestrictionGuard
import site.lynkco.xboxpad.z10.services.QrCodeGenerator
import site.lynkco.xboxpad.z10.services.StreamSessionManager
import site.lynkco.xboxpad.z10.services.XboxAuthService
import site.lynkco.xboxpad.z10.services.XboxCloudApi
import site.lynkco.xboxpad.z10.services.XboxHomeApi
import site.lynkco.xboxpad.z10.storage.AppStore

class MainActivity : AppCompatActivity() {
    private val uiScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private lateinit var store: AppStore
    private lateinit var authService: XboxAuthService
    private lateinit var gamepadController: GamepadController
    private lateinit var drivingGuard: DrivingRestrictionGuard

    private var settings: AppSettings = AppSettings()
    private var currentTab: Int = TAB_HOME
    private var consoles: List<XboxConsole> = emptyList()
    private var cloudGames: List<CloudGame> = emptyList()
    private var cloudFilter: Int = 0 // 0=all, 1=recent, 2=favorites
    private var cloudSearchQuery: String = ""
    private var relayProbes: List<RelayNodeProbe> = emptyList()
    private var stunProbing: Boolean = false
    private var connectedDevices: List<ConnectedGamepadInfo> = emptyList()
    private var selectedRumbleDeviceId: Int = -1
    private var loginJob: Job? = null

    private lateinit var rootFrame: FrameLayout
    private lateinit var tabButtons: List<Button>
    private lateinit var accountButton: Button
    private lateinit var headerGuardBadge: TextView
    private lateinit var contentHost: FrameLayout

    private lateinit var homeTabView: View
    private lateinit var cloudTabView: View
    private lateinit var gamepadTabView: View
    private lateinit var settingsTabView: View

    // Home Tab widgets
    private lateinit var homeStatusText: TextView
    private lateinit var homeConsoleList: LinearLayout

    // Cloud Tab widgets
    private lateinit var cloudStatusText: TextView
    private lateinit var cloudRegionBar: LinearLayout
    private lateinit var cloudFilterBar: LinearLayout
    private lateinit var cloudGrid: GridLayout

    // Gamepad Diagnostics widgets
    private lateinit var xkeyStatusBadge: TextView
    private lateinit var xkeyStatusDetail: TextView
    private lateinit var xkeyOpenButton: Button
    private lateinit var rawKeyEchoText: TextView
    private lateinit var gamepadDeviceList: LinearLayout
    private lateinit var gamepadVisualizer: GamepadVisualizerView
    private lateinit var gamepadSummaryText: TextView
    private lateinit var diagSwapSwitch: SwitchCompat
    private lateinit var diagComboNexusSwitch: SwitchCompat

    // Settings & Network Probe widgets
    private lateinit var settingsBitrateLabel: TextView
    private lateinit var settingsBitrateSeek: SeekBar
    private lateinit var settingsDelayLabel: TextView
    private lateinit var settingsDelaySeek: SeekBar
    private lateinit var stunProbeResultsContainer: LinearLayout
    private lateinit var stunProbeStatusText: TextView
    private lateinit var settingsGuardStatusText: TextView
    private lateinit var settingsLogoutBtn: Button
    private lateinit var iceUrlEdit: EditText
    private lateinit var iceUserEdit: EditText
    private lateinit var icePassEdit: EditText

    // Login QR Modal
    private lateinit var loginModalOverlay: FrameLayout
    private lateinit var qrImageView: ImageView
    private lateinit var userCodeText: TextView
    private lateinit var verifyUriText: TextView
    private lateinit var loginStatusText: TextView

    // Driving Safety Overlay
    private lateinit var drivingGuardOverlay: DrivingGuardOverlayView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        store = AppStore(this)
        settings = store.loadSettings()
        authService = XboxAuthService(store)
        gamepadController = GamepadController(this)
        gamepadController.updateSettings(settings)

        Log.i(
            TAG,
            "XboxPad Z10 startup: nativeLoaded=${XboxPadNative.isLoaded} hasBuiltinIce=${XboxPadNative.hasBuiltinIce()}"
        )

        buildRootUi()
        setContentView(rootFrame)
        applyZ10WindowBaseline(this, rootFrame)

        gamepadController.onDevicesChanged = { list ->
            connectedDevices = list
            selectedRumbleDeviceId = list.firstOrNull { it.isGamepad && it.hasVibrator }?.deviceId
                ?: list.firstOrNull { it.isGamepad }?.deviceId
                ?: -1
            renderGamepadDeviceList()
        }
        gamepadController.onDiagnosticsStateChanged = { state ->
            gamepadVisualizer.updateState(state)
        }
        gamepadController.onRawKeyEvent = { info ->
            rawKeyEchoText.text = info.formatLine()
            rawKeyEchoText.setTextColor(UiColors.EMERALD_BRIGHT)
        }

        drivingGuard = DrivingRestrictionGuard(this) { state, restricted ->
            drivingGuardOverlay.updateRestrictionState(state, restricted)
            updateGuardBadges(state, restricted)
            XboxPadNative.setGuardMuted(restricted)
            gamepadController.setGuardBlocked(restricted)
        }

        updateAccountHeader()
        handleLaunchIntent(intent)

        if (authService.hasCachedLogin()) {
            refreshHomeConsoles(forceToken = false)
        } else {
            renderHomeConsoles()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    override fun onStart() {
        super.onStart()
        syncPersistedSettingsToUi()
        gamepadController.register()
        refreshXkeyStatus()
        drivingGuard.start()
        enterImmersiveMode(this)
    }

    private fun syncPersistedSettingsToUi() {
        val latest = store.loadSettings()
        if (latest != settings) {
            settings = latest
            gamepadController.updateSettings(settings)
            if (::settingsBitrateSeek.isInitialized) {
                settingsBitrateLabel.text = "码率上限: ${settings.maxBitrateMbps} Mbps"
                settingsBitrateSeek.progress = (settings.maxBitrateMbps - 4).coerceIn(0, 56)
            }
            if (::settingsDelaySeek.isInitialized) {
                settingsDelayLabel.text = "抖动延迟上限: ${settings.maxVideoDelayMs} ms"
                settingsDelaySeek.progress = (settings.maxVideoDelayMs - 60).coerceIn(0, 160)
            }
        }
    }

    override fun onStop() {
        drivingGuard.stop()
        gamepadController.unregister()
        super.onStop()
    }

    override fun onDestroy() {
        loginJob?.cancel()
        authService.cancelDeviceCodePolling()
        uiScope.cancel()
        super.onDestroy()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            enterImmersiveMode(this)
        }
    }

    private fun handleLaunchIntent(launchIntent: Intent?) {
        if (launchIntent == null) return
        if (launchIntent.getBooleanExtra(StreamActivity.EXTRA_SELFTEST_H264, false)) {
            startActivity(
                Intent(this, StreamActivity::class.java)
                    .putExtra(StreamActivity.EXTRA_SELFTEST_H264, true)
            )
            return
        }
        when (launchIntent.getStringExtra(EXTRA_INITIAL_TAB)?.lowercase()) {
            "home" -> selectTab(TAB_HOME)
            "cloud" -> selectTab(TAB_CLOUD)
            "gamepad" -> selectTab(TAB_GAMEPAD)
            "settings" -> selectTab(TAB_SETTINGS)
        }
        if (launchIntent.getBooleanExtra(EXTRA_AUTO_LOGIN_QR, false)) {
            openDeviceCodeLoginModal()
        }
        if (launchIntent.getBooleanExtra(EXTRA_AUTO_PROBE_STUN, false)) {
            selectTab(TAB_SETTINGS)
            runNetworkStunProbe()
        }
    }

    private fun buildRootUi() {
        rootFrame = FrameLayout(this).apply {
            setBackgroundColor(UiColors.BG_CANVAS)
        }

        val mainColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }

        // Top Navigation Bar
        val topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setBackgroundColor(Color.parseColor("#0B1218"))
            setPadding(dp(32), dp(14), dp(32), dp(14))
        }

        val brandCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        val brandTitle = TextView(this).apply {
            text = "XboxPad Z10"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            letterSpacing = -0.02f
        }
        val brandSub = makeBodyLabel(this, "xHome · xCloud · RustCore Native", 12f, UiColors.EMERALD_BRIGHT)
        brandCol.addView(brandTitle)
        brandCol.addView(brandSub)
        topBar.addView(brandCol, LinearLayout.LayoutParams(dp(230), LinearLayout.LayoutParams.WRAP_CONTENT))

        // 4 Main Tabs (Touch + LB/RB Gamepad Switching)
        val tabBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val tabTitles = listOf("我的主机", "云游戏", "手柄诊断", "设置与网络")
        tabButtons = tabTitles.mapIndexed { idx, title ->
            Button(this).apply {
                text = title
                isAllCaps = false
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
                minHeight = dp(48)
                minimumHeight = dp(48)
                setPadding(dp(22), dp(10), dp(22), dp(10))
                stateListAnimator = null
                isFocusable = true
                setOnClickListener { selectTab(idx) }
            }.also { btn ->
                tabBar.addView(
                    btn,
                    LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { marginEnd = dp(10) }
                )
            }
        }
        val lbRbHint = makeBodyLabel(this, "LB / RB 切页", 12f, UiColors.TEXT_MUTED)
        tabBar.addView(
            lbRbHint,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(8) }
        )
        topBar.addView(tabBar, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        headerGuardBadge = makePillBadge(
            this,
            "P 挡就绪",
            UiColors.EMERALD_BRIGHT,
            UiColors.EMERALD_SOFT,
            Color.parseColor("#1D4D3F")
        )
        topBar.addView(
            headerGuardBadge,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(14) }
        )

        accountButton = makePrimaryButton(this, "扫码登录") {
            if (authService.hasCachedLogin()) {
                selectTab(TAB_SETTINGS)
            } else {
                openDeviceCodeLoginModal()
            }
        }
        topBar.addView(accountButton)

        mainColumn.addView(topBar, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ))

        val divider = View(this).apply { setBackgroundColor(UiColors.BORDER_SUBTLE) }
        mainColumn.addView(divider, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(1)))

        // Content Host for 4 Tabs
        contentHost = FrameLayout(this)
        homeTabView = buildHomeTab()
        cloudTabView = buildCloudTab()
        gamepadTabView = buildGamepadTab()
        settingsTabView = buildSettingsTab()

        contentHost.addView(homeTabView)
        contentHost.addView(cloudTabView)
        contentHost.addView(gamepadTabView)
        contentHost.addView(settingsTabView)

        mainColumn.addView(contentHost, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ))

        rootFrame.addView(mainColumn, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))

        // Login QR Modal
        loginModalOverlay = buildLoginQrModal()
        rootFrame.addView(loginModalOverlay, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))

        // Driving Guard Fullscreen Overlay
        drivingGuardOverlay = DrivingGuardOverlayView(this)
        rootFrame.addView(drivingGuardOverlay, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT
        ))

        selectTab(TAB_HOME)
    }

    private fun selectTab(tabIndex: Int) {
        currentTab = tabIndex.coerceIn(0, 3)
        homeTabView.visibility = if (currentTab == TAB_HOME) View.VISIBLE else View.GONE
        cloudTabView.visibility = if (currentTab == TAB_CLOUD) View.VISIBLE else View.GONE
        gamepadTabView.visibility = if (currentTab == TAB_GAMEPAD) View.VISIBLE else View.GONE
        settingsTabView.visibility = if (currentTab == TAB_SETTINGS) View.VISIBLE else View.GONE

        tabButtons.forEachIndexed { idx, btn ->
            val active = idx == currentTab
            btn.setTextColor(if (active) UiColors.EMERALD_BRIGHT else UiColors.TEXT_SECONDARY)
            btn.background = makeInteractiveDrawable(
                this,
                normalFill = if (active) UiColors.EMERALD_SOFT else Color.TRANSPARENT,
                pressedFill = UiColors.EMERALD_SOFT,
                normalBorder = if (active) Color.parseColor("#1D4D3F") else Color.TRANSPARENT,
                radiusDp = 12
            )
        }

        if (currentTab == TAB_CLOUD && authService.hasCachedLogin() && cloudGames.isEmpty()) {
            refreshCloudGames(forceToken = false)
        } else if (currentTab == TAB_GAMEPAD) {
            refreshXkeyStatus()
            gamepadController.refreshDevices()
        } else if (currentTab == TAB_SETTINGS && relayProbes.isEmpty() && !stunProbing) {
            runNetworkStunProbe()
        }
    }

    // ==================== TAB 1: xHome Remote Play ====================

    private fun buildHomeTab(): View {
        val scroll = ScrollView(this).apply { isFillViewport = true }
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(40), dp(28), dp(40), dp(36))
        }

        val headerRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val titleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(makeSectionHeading(this, "我的 Xbox 主机"))
        homeStatusText = makeBodyLabel(this, "支持局域网直连、公网远程串流与 SmartGlass UDP 5050 局域网唤醒", 14f)
        titleCol.addView(homeStatusText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(4) })
        headerRow.addView(titleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        headerRow.addView(makeSecondaryButton(this, "刷新主机") {
            if (authService.hasCachedLogin()) {
                refreshHomeConsoles(forceToken = true)
            } else {
                openDeviceCodeLoginModal()
            }
        })
        container.addView(headerRow)

        homeConsoleList = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        container.addView(
            homeConsoleList,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(24) }
        )

        scroll.addView(container)
        return scroll
    }

    private fun renderHomeConsoles() {
        homeConsoleList.removeAllViews()
        if (!authService.hasCachedLogin()) {
            val hero = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 18)
                setPadding(dp(40), dp(36), dp(40), dp(36))
            }
            hero.addView(TextView(this).apply {
                text = "连接你的 Xbox 主机与云游戏库"
                setTextColor(UiColors.TEXT_PRIMARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            })
            hero.addView(
                makeBodyLabel(
                    this,
                    "手机扫码登录微软账号即可拉取名下 Xbox 主机与 Xbox Cloud Gaming 游戏库。当前亦可免登录直接进入「手柄诊断」验证 Xkey 蓝牙/USB 手柄透传，或进入「设置与网络」实测公网 STUN 延迟。",
                    15f
                ).apply { setLineSpacing(dpF(4f), 1.0f) },
                LinearLayout.LayoutParams(dp(900), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                    topMargin = dp(12)
                }
            )
            // Left-aligned hero CTA: primary on left, secondary to the right
            val btnRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.START
            }
            btnRow.addView(makePrimaryButton(this, "扫码登录微软账号") {
                openDeviceCodeLoginModal()
            })
            btnRow.addView(
                makeSecondaryButton(this, "手柄诊断") { selectTab(TAB_GAMEPAD) },
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginStart = dp(12) }
            )
            btnRow.addView(
                makeSecondaryButton(this, "网络体检") {
                    selectTab(TAB_SETTINGS)
                    runNetworkStunProbe()
                },
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginStart = dp(12) }
            )
            hero.addView(btnRow, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(24) })

            homeConsoleList.addView(hero)
            return
        }

        if (consoles.isEmpty()) {
            val emptyCard = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 16)
                setPadding(dp(32), dp(28), dp(32), dp(28))
            }
            emptyCard.addView(makeSectionHeading(this, "尚未发现可远程游玩的主机"))
            emptyCard.addView(
                makeBodyLabel(this, "请在 Xbox 设置 → 设备和连接 → 远程功能 中勾选「启用远程功能」，然后点击右上角刷新主机", 14f),
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
            )
            homeConsoleList.addView(emptyCard)
            return
        }

        consoles.forEach { console ->
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 16)
                setPadding(dp(28), dp(22), dp(28), dp(22))
            }
            val infoCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            val nameRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            nameRow.addView(TextView(this).apply {
                text = console.deviceName
                setTextColor(UiColors.TEXT_PRIMARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            })
            val badgeColor = when {
                console.isOnline() -> UiColors.EMERALD_BRIGHT
                console.isStandby() -> UiColors.AMBER
                else -> UiColors.TEXT_MUTED
            }
            val badgeBg = when {
                console.isOnline() -> UiColors.EMERALD_SOFT
                console.isStandby() -> UiColors.AMBER_SOFT
                else -> UiColors.BG_ELEVATED
            }
            nameRow.addView(
                makePillBadge(this, console.powerDisplayText(), badgeColor, badgeBg, UiColors.BORDER_SUBTLE),
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginStart = dp(14) }
            )
            infoCol.addView(nameRow)
            infoCol.addView(
                makeBodyLabel(this, "${console.friendlyConsoleType()} · LiveID ${console.serverId}", 13f, UiColors.TEXT_SECONDARY),
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(6) }
            )
            card.addView(infoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

            // Right-aligned action group: secondary on left, solid primary anchored to right edge
            val actions = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
            }
            actions.addView(makeSecondaryButton(this, "LAN 唤醒") {
                wakeConsole(console)
            })
            actions.addView(
                makePrimaryButton(this, "开始串流") {
                    launchStream("home", console.serverId, console.deviceName, console.friendlyConsoleType())
                },
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginStart = dp(12) }
            )
            card.addView(actions)

            homeConsoleList.addView(card, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(14) })
        }
    }

    private fun refreshHomeConsoles(forceToken: Boolean) {
        homeStatusText.text = "正在获取 Xbox 主机列表"
        uiScope.launch {
            try {
                val snapshot = authService.getValidSessionSnapshot(
                    forceRefresh = forceToken,
                    forceRegionIP = settings.forceRegionIP,
                    requireCloud = false
                )
                val baseUri = AuthTokenUtils.resolveStreamingBaseUri(snapshot.xHomeToken, settings.selectedHomeRegion)
                val list = XboxHomeApi.fetchConsoles(baseUri, snapshot.xHomeToken.gsToken)
                consoles = list
                homeStatusText.text = "已同步 ${list.size} 台 Xbox 主机"
                renderHomeConsoles()
                if (store.loadGamertag().isBlank()) {
                    val tag = XboxHomeApi.fetchGamertag(snapshot.webToken)
                    if (tag.isNotBlank()) {
                        store.saveGamertag(tag)
                        updateAccountHeader()
                    }
                }
            } catch (e: Exception) {
                homeStatusText.text = e.message ?: "刷新主机失败"
                renderHomeConsoles()
            }
        }
    }

    private fun wakeConsole(console: XboxConsole) {
        XboxHomeApi.sendLocalSmartGlassWakeUp(console.serverId)
        Toast.makeText(this, "已向 ${console.deviceName} 发送 SmartGlass UDP 5050 局域网唤醒包", Toast.LENGTH_SHORT).show()
        uiScope.launch {
            runCatching {
                val snap = authService.getValidSessionSnapshot(false, settings.forceRegionIP, false)
                XboxHomeApi.sendPowerCommand(console.serverId, true, snap.webToken)
            }
        }
    }

    // ==================== TAB 2: xCloud Cloud Gaming ====================

    private fun buildCloudTab(): View {
        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(40), dp(24), dp(40), dp(24))
        }

        val topRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val titleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(makeSectionHeading(this, "Xbox Cloud Gaming"))
        cloudStatusText = makeBodyLabel(this, "选择区服节点即可云端即点即玩", 14f)
        titleCol.addView(cloudStatusText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(4) })
        topRow.addView(titleCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        val searchBox = EditText(this).apply {
            hint = "搜索游戏名称"
            setHintTextColor(UiColors.TEXT_MUTED)
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            background = makeCardDrawable(this@MainActivity, UiColors.BG_INPUT, UiColors.BORDER_SUBTLE, 12)
            setPadding(dp(16), dp(10), dp(16), dp(10))
            isSingleLine = true
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    cloudSearchQuery = s?.toString().orEmpty().trim()
                    renderCloudGrid()
                }
                override fun afterTextChanged(s: Editable?) = Unit
            })
        }
        topRow.addView(searchBox, LinearLayout.LayoutParams(dp(300), dp(46)).apply { marginEnd = dp(12) })
        topRow.addView(makeSecondaryButton(this, "刷新游戏库") {
            if (authService.hasCachedLogin()) {
                refreshCloudGames(forceToken = true)
            } else {
                openDeviceCodeLoginModal()
            }
        })
        outer.addView(topRow)

        // Region & Filter bars
        val controlsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        cloudRegionBar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        cloudFilterBar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        controlsRow.addView(cloudRegionBar, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        controlsRow.addView(cloudFilterBar)
        outer.addView(controlsRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(16) })

        rebuildCloudRegionAndFilterBars()

        val scroll = ScrollView(this)
        cloudGrid = GridLayout(this).apply {
            columnCount = 4
            useDefaultMargins = false
        }
        scroll.addView(cloudGrid, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT
        ))
        outer.addView(scroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { topMargin = dp(18) })

        renderCloudGrid()
        return outer
    }

    private fun rebuildCloudRegionAndFilterBars() {
        cloudRegionBar.removeAllViews()
        CloudRegionPresets.ALL.forEach { preset ->
            val selected = settings.forceRegionIP == preset.ip
            val chip = Button(this).apply {
                text = preset.name
                isAllCaps = false
                setTextColor(if (selected) UiColors.EMERALD_BRIGHT else UiColors.TEXT_SECONDARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                minHeight = dp(38)
                minimumHeight = dp(38)
                setPadding(dp(14), dp(6), dp(14), dp(6))
                background = makeInteractiveDrawable(
                    this@MainActivity,
                    normalFill = if (selected) UiColors.EMERALD_SOFT else UiColors.BG_SURFACE,
                    pressedFill = UiColors.EMERALD_SOFT,
                    normalBorder = if (selected) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE,
                    radiusDp = 999
                )
                stateListAnimator = null
                setOnClickListener {
                    updateSettings(settings.copy(forceRegionIP = preset.ip))
                    rebuildCloudRegionAndFilterBars()
                    if (authService.hasCachedLogin()) {
                        refreshCloudGames(forceToken = true)
                    }
                }
            }
            cloudRegionBar.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(8) })
        }

        cloudFilterBar.removeAllViews()
        listOf("全部", "最近游玩", "收藏").forEachIndexed { idx, label ->
            val selected = cloudFilter == idx
            val chip = Button(this).apply {
                text = label
                isAllCaps = false
                setTextColor(if (selected) UiColors.TEXT_PRIMARY else UiColors.TEXT_SECONDARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                minHeight = dp(38)
                minimumHeight = dp(38)
                setPadding(dp(14), dp(6), dp(14), dp(6))
                background = makeInteractiveDrawable(
                    this@MainActivity,
                    normalFill = if (selected) UiColors.BG_ELEVATED else Color.TRANSPARENT,
                    pressedFill = UiColors.BG_ELEVATED,
                    normalBorder = if (selected) UiColors.BORDER_SUBTLE else Color.TRANSPARENT,
                    radiusDp = 999
                )
                stateListAnimator = null
                setOnClickListener {
                    cloudFilter = idx
                    rebuildCloudRegionAndFilterBars()
                    renderCloudGrid()
                }
            }
            cloudFilterBar.addView(chip, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(6) })
        }
    }

    private fun refreshCloudGames(forceToken: Boolean) {
        cloudStatusText.text = "正在加载云游戏目录（节点：${CloudRegionPresets.labelForIp(settings.forceRegionIP)}）"
        uiScope.launch {
            try {
                val snapshot = authService.getValidSessionSnapshot(
                    forceRefresh = forceToken,
                    forceRegionIP = settings.forceRegionIP,
                    requireCloud = true
                )
                val cloudBundle = snapshot.xCloudToken
                    ?: throw IllegalStateException(
                        authService.lastCloudAuthError.ifBlank { "当前地区未获取到 xCloud 凭证，请切换日本 / 韩国 / 美国节点" }
                    )
                val baseUri = AuthTokenUtils.resolveStreamingBaseUri(cloudBundle, settings.selectedCloudRegion)
                val games = XboxCloudApi.fetchCloudGames(
                    baseUri = baseUri,
                    gsToken = cloudBundle.gsToken,
                    preferredLanguage = settings.preferredLanguage,
                    market = cloudBundle.market,
                    forwardedIP = cloudBundle.resolvedRegionIP.ifBlank { settings.forceRegionIP }
                )
                cloudGames = games
                cloudStatusText.text = "已加载 ${games.size} 款云游戏 · 当前节点 ${CloudRegionPresets.labelForIp(settings.forceRegionIP)}"
                renderCloudGrid()
            } catch (e: Exception) {
                cloudStatusText.text = e.message ?: "加载云游戏失败"
                renderCloudGrid()
            }
        }
    }

    private fun renderCloudGrid() {
        cloudGrid.removeAllViews()
        val filtered = cloudGames.filter { game ->
            val matchFilter = when (cloudFilter) {
                1 -> game.isRecent
                2 -> settings.favoriteGameIds.contains(game.productId)
                else -> true
            }
            val matchQuery = cloudSearchQuery.isBlank() ||
                game.title.contains(cloudSearchQuery, ignoreCase = true) ||
                game.publisher.contains(cloudSearchQuery, ignoreCase = true)
            matchFilter && matchQuery
        }.take(60)

        if (filtered.isEmpty()) {
            val msg = if (!authService.hasCachedLogin()) {
                "请先扫码登录微软账号（需 Xbox Game Pass Ultimate 或免费云游戏权限）"
            } else if (cloudGames.isEmpty()) {
                "点击右上角「刷新游戏库」或切换上方日/韩/美区服节点"
            } else {
                "没有匹配当前筛选条件的游戏"
            }
            val hint = makeBodyLabel(this, msg, 15f).apply {
                setPadding(dp(8), dp(24), dp(8), dp(24))
            }
            cloudGrid.addView(hint)
            return
        }

        val cardWidth = dp(350)
        filtered.forEach { game ->
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
                setPadding(dp(14), dp(14), dp(14), dp(14))
            }

            val coverView = ImageView(this).apply {
                scaleType = ImageView.ScaleType.CENTER_CROP
                setBackgroundColor(Color.parseColor("#0D171E"))
            }
            card.addView(coverView, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(164)))

            val imgUrl = game.tileImageUrl.ifBlank { game.posterImageUrl }
            if (imgUrl.isNotBlank()) {
                uiScope.launch {
                    val bmp = CoverImageCache.load(imgUrl)
                    if (bmp != null) {
                        coverView.setImageBitmap(bmp)
                    }
                }
            }

            card.addView(TextView(this).apply {
                text = game.title
                setTextColor(UiColors.TEXT_PRIMARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15.5f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
                maxLines = 1
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10) })

            card.addView(
                makeBodyLabel(this, game.publisher.ifBlank { "Xbox Cloud" }, 12.5f, UiColors.TEXT_MUTED).apply {
                    maxLines = 1
                },
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(2) }
            )

            val isFav = settings.favoriteGameIds.contains(game.productId)
            val actionRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
            }
            actionRow.addView(makeSecondaryButton(this, if (isFav) "已收藏" else "收藏") {
                val nextFavs = settings.favoriteGameIds.toMutableSet()
                if (isFav) nextFavs.remove(game.productId) else nextFavs.add(game.productId)
                updateSettings(settings.copy(favoriteGameIds = nextFavs))
                renderCloudGrid()
            }.apply {
                minHeight = dp(40)
                minimumHeight = dp(40)
                setPadding(dp(12), dp(6), dp(12), dp(6))
            })
            actionRow.addView(
                makePrimaryButton(this, "开玩") {
                    launchStream("cloud", game.titleId, game.title, game.publisher)
                }.apply {
                    minHeight = dp(40)
                    minimumHeight = dp(40)
                    setPadding(dp(16), dp(6), dp(16), dp(6))
                },
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginStart = dp(8) }
            )
            card.addView(actionRow, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(10) })

            val glp = GridLayout.LayoutParams().apply {
                width = cardWidth
                height = GridLayout.LayoutParams.WRAP_CONTENT
                setMargins(0, 0, dp(16), dp(16))
            }
            cloudGrid.addView(card, glp)
        }
    }

    // ==================== TAB 3: Gamepad & Peripheral Diagnostics ====================

    private fun buildGamepadTab(): View {
        val outer = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(40), dp(20), dp(40), dp(20))
        }

        // Top Xkey Bluetooth/USB Gamepad Passthrough Status Bar
        val xkeyBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(22), dp(14), dp(22), dp(14))
        }
        val xkeyInfoCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val xkeyTopRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        xkeyTopRow.addView(TextView(this).apply {
            text = "Xkey 蓝牙 / USB 手柄直通"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        })
        xkeyStatusBadge = makePillBadge(
            this,
            "检测中",
            UiColors.TEXT_SECONDARY,
            UiColors.BG_ELEVATED,
            UiColors.BORDER_SUBTLE
        )
        xkeyTopRow.addView(xkeyStatusBadge, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginStart = dp(12) })
        xkeyInfoCol.addView(xkeyTopRow)

        xkeyStatusDetail = makeBodyLabel(
            this,
            "正在检测车机 Xkey 直通服务状态",
            13f,
            UiColors.TEXT_SECONDARY
        )
        xkeyInfoCol.addView(xkeyStatusDetail, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(4) })
        xkeyBar.addView(xkeyInfoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        xkeyOpenButton = makePrimaryButton(this, "打开 Xkey 管理蓝牙/USB 手柄") {
            launchXkeyApp()
        }.apply {
            visibility = View.GONE
        }
        xkeyBar.addView(xkeyOpenButton, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginStart = dp(16) })

        outer.addView(xkeyBar, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ))

        val split = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }

        // Left Column: Connected InputDevice inventory + Switches
        val leftCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        val leftHeader = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val titleStack = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleStack.addView(makeSectionHeading(this, "手柄与外设诊断"))
        gamepadSummaryText = makeBodyLabel(this, "实时枚举蓝牙 / USB / Xkey 透传外设", 13.5f)
        titleStack.addView(gamepadSummaryText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(4) })
        leftHeader.addView(titleStack, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        leftHeader.addView(makeSecondaryButton(this, "刷新外设") {
            refreshXkeyStatus()
            gamepadController.refreshDevices()
        })
        leftCol.addView(leftHeader)

        // Layout Switches Card
        val switchCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(20), dp(12), dp(20), dp(12))
        }
        diagSwapSwitch = makeSettingSwitchRow(
            switchCard,
            "Switch 布局互换 (A↔B / X↔Y)",
            "适配任天堂系手柄或偏好日系确认键位",
            settings.swapNintendoButtons
        ) { checked ->
            updateSettings(settings.copy(swapNintendoButtons = checked))
        }
        diagComboNexusSwitch = makeSettingSwitchRow(
            switchCard,
            "View + Menu 组合触发 Xbox 西瓜键",
            "无独立 Mode 键或系统拦截西瓜键时的兜底组合",
            settings.comboNexusEnabled
        ) { checked ->
            updateSettings(settings.copy(comboNexusEnabled = checked))
        }
        leftCol.addView(switchCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        val devScroll = ScrollView(this)
        gamepadDeviceList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        devScroll.addView(gamepadDeviceList)
        leftCol.addView(devScroll, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { topMargin = dp(12) })

        split.addView(leftCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 0.45f))

        // Right Column: Live Raw Key Echo + Gamepad Visualizer + Rumble Motor Self-Test
        val rightCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(28), 0, 0, 0)
        }
        rightCol.addView(makeSectionHeading(this, "实时按键与模拟轴监控"))
        rightCol.addView(
            makeBodyLabel(this, "按下任意物理手柄按键、扳机或推摇杆，下方原始键值、坐标与亮灯实时反馈", 13.5f),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(4) }
        )

        val rawKeyCard = FrameLayout(this).apply {
            background = makeCardDrawable(this@MainActivity, UiColors.BG_INPUT, UiColors.BORDER_SUBTLE, 10)
            setPadding(dp(16), dp(10), dp(16), dp(10))
        }
        rawKeyEchoText = makeTabularText(
            this,
            "最近原始按键事件：等待按下任意手柄或外设按键 (keyCode=--  scanCode=--  dev=--)",
            12.5f,
            UiColors.TEXT_SECONDARY
        ).apply {
            maxLines = 1
        }
        rawKeyCard.addView(rawKeyEchoText)
        rightCol.addView(rawKeyCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(10) })

        gamepadVisualizer = GamepadVisualizerView(this)
        rightCol.addView(gamepadVisualizer, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { topMargin = dp(12) })

        val rumbleBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(20), dp(12), dp(20), dp(12))
        }
        rumbleBar.addView(
            makeBodyLabel(this, "马达震动自测", 15f, UiColors.TEXT_PRIMARY).apply {
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            },
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        )
        rumbleBar.addView(makeSecondaryButton(this, "左马达震动") {
            runRumbleSelfTest(strong = 0.85f, weak = 0f, label = "左强震马达")
        })
        rumbleBar.addView(
            makeSecondaryButton(this, "右马达震动") {
                runRumbleSelfTest(strong = 0f, weak = 0.85f, label = "右高频马达")
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(10) }
        )
        rumbleBar.addView(
            makePrimaryButton(this, "双马达齐震") {
                runRumbleSelfTest(strong = 0.9f, weak = 0.9f, label = "双马达")
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(10) }
        )
        rightCol.addView(rumbleBar, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(12) })

        split.addView(rightCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 0.55f))
        outer.addView(split, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            0,
            1f
        ).apply { topMargin = dp(16) })

        refreshXkeyStatus()
        return outer
    }

    private fun refreshXkeyStatus() {
        val pkgInfo = try {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(XKEY_PACKAGE_NAME, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            null
        } catch (_: Exception) {
            null
        }

        if (pkgInfo != null) {
            val ver = pkgInfo.versionName?.takeIf { it.isNotBlank() } ?: "已安装"
            xkeyStatusBadge.text = "已安装 v$ver"
            xkeyStatusBadge.setTextColor(UiColors.EMERALD_BRIGHT)
            xkeyStatusBadge.background = makeCardDrawable(
                this,
                UiColors.EMERALD_SOFT,
                Color.parseColor("#1D4D3F"),
                999
            )
            xkeyStatusDetail.text =
                "蓝牙 BLE HOGP 与 USB HID 手柄直通就绪 · 已启用 Xbox BLE (0B13/0B05/0B22) View/西瓜键映射与 12.5% 死区保底"
            xkeyOpenButton.visibility = View.VISIBLE
        } else {
            xkeyStatusBadge.text = "未安装 Xkey"
            xkeyStatusBadge.setTextColor(UiColors.AMBER)
            xkeyStatusBadge.background = makeCardDrawable(
                this,
                UiColors.AMBER_SOFT,
                UiColors.BORDER_SUBTLE,
                999
            )
            xkeyStatusDetail.text = "如需蓝牙/USB 手柄直通，请先安装并开启 Xkey"
            xkeyOpenButton.visibility = View.GONE
        }
    }

    private fun launchXkeyApp() {
        val launchIntent = packageManager.getLaunchIntentForPackage(XKEY_PACKAGE_NAME)
        if (launchIntent != null) {
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(launchIntent)
        } else {
            Toast.makeText(this, "无法打开 Xkey，请确认已安装 com.lynkco.xkey", Toast.LENGTH_SHORT).show()
        }
    }

    private fun runRumbleSelfTest(strong: Float, weak: Float, label: String) {
        val ok = gamepadController.testRumble(selectedRumbleDeviceId, strong, weak, 280)
        val msg = if (ok) "已向当前手柄发送 $label 震动脉冲" else "未检测到支持震动马达的物理手柄"
        Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
    }

    private fun renderGamepadDeviceList() {
        gamepadDeviceList.removeAllViews()
        val gpCount = connectedDevices.count { it.isGamepad }
        gamepadSummaryText.text = "已识别 $gpCount 个游戏手柄 · 共 ${connectedDevices.size} 个系统 InputDevice"

        if (connectedDevices.isEmpty()) {
            gamepadDeviceList.addView(makeBodyLabel(this, "未检测到输入设备", 14f))
            return
        }

        connectedDevices.forEach { dev ->
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = makeCardDrawable(
                    this@MainActivity,
                    fillColor = if (dev.isGamepad) UiColors.BG_ELEVATED else UiColors.BG_SURFACE,
                    borderColor = if (dev.isGamepad) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE,
                    radiusDp = 12
                )
                setPadding(dp(18), dp(14), dp(18), dp(14))
            }
            val headRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val slotTag = if (dev.slotIndex >= 0) "P${dev.slotIndex + 1} 手柄" else "系统外设"
            headRow.addView(
                makePillBadge(
                    this,
                    slotTag,
                    if (dev.isGamepad) UiColors.EMERALD_BRIGHT else UiColors.TEXT_MUTED,
                    if (dev.isGamepad) UiColors.EMERALD_SOFT else UiColors.BG_CANVAS,
                    UiColors.BORDER_SUBTLE
                )
            )
            headRow.addView(TextView(this).apply {
                text = dev.name
                setTextColor(UiColors.TEXT_PRIMARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
                maxLines = 1
            }, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(10)
            })
            headRow.addView(makeTabularText(this, dev.vidPidHex(), 12.5f, UiColors.TEXT_SECONDARY))
            card.addView(headRow)

            val vibLabel = if (dev.hasVibrator) "支持震动 (${dev.vibratorCount} 马达)" else "无震动马达"
            val meta = "ID #${dev.deviceId} · ${dev.busType} · ${dev.supportedButtonsSummary} · $vibLabel"
            card.addView(
                makeBodyLabel(this, meta, 12.5f, UiColors.TEXT_SECONDARY),
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
            )
            if (dev.supportedAxes.isNotEmpty()) {
                card.addView(
                    makeTabularText(this, "轴: ${dev.supportedAxes.joinToString(" / ")}", 11.5f, UiColors.TEXT_MUTED),
                    LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT,
                        LinearLayout.LayoutParams.WRAP_CONTENT
                    ).apply { topMargin = dp(4) }
                )
            }

            gamepadDeviceList.addView(card, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) })
        }
    }

    // ==================== TAB 4: Settings & Network STUN Health Check ====================

    private fun buildSettingsTab(): View {
        val scroll = ScrollView(this)
        val split = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(40), dp(24), dp(40), dp(36))
        }

        // Left Column: Stream Parameters + Guard + Account
        val leftCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        leftCol.addView(makeSectionHeading(this, "串流画质与网络参数"))

        val videoCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(24), dp(20), dp(24), dp(20))
        }

        // Resolution selector
        videoCard.addView(makeBodyLabel(this, "目标分辨率", 14f, UiColors.TEXT_PRIMARY))
        val resRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val resOptions = listOf(
            StreamResolution.P720 to "720p",
            StreamResolution.P1080 to "1080p (推荐·稳帧)",
            StreamResolution.P1080_HQ to "1080p HQ (2K·局域网)"
        )
        val resBtns = mutableListOf<Pair<Int, Button>>()
        resOptions.forEach { (code, label) ->
            val btn = Button(this).apply {
                text = label
                isAllCaps = false
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                minHeight = dp(42)
                minimumHeight = dp(42)
                setPadding(dp(18), dp(8), dp(18), dp(8))
                stateListAnimator = null
            }
            resBtns.add(code to btn)
            resRow.addView(btn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(10) })
        }
        fun refreshResButtons() {
            resBtns.forEach { (code, b) ->
                val active = settings.resolution == code
                b.setTextColor(if (active) UiColors.EMERALD_BRIGHT else UiColors.TEXT_SECONDARY)
                b.background = makeInteractiveDrawable(
                    this,
                    normalFill = if (active) UiColors.EMERALD_SOFT else UiColors.BG_ELEVATED,
                    pressedFill = UiColors.EMERALD_SOFT,
                    normalBorder = if (active) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE,
                    radiusDp = 10
                )
            }
        }
        resBtns.forEach { (code, b) ->
            b.setOnClickListener {
                updateSettings(settings.copy(resolution = code))
                refreshResButtons()
            }
        }
        refreshResButtons()
        videoCard.addView(resRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(10) })

        // Bitrate ceiling slider 4..60 Mbps
        settingsBitrateLabel = makeTabularText(this, "码率上限: ${settings.maxBitrateMbps} Mbps", 14f, UiColors.TEXT_PRIMARY)
        videoCard.addView(settingsBitrateLabel, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(20) })
        settingsBitrateSeek = SeekBar(this).apply {
            max = 56 // 4..60
            progress = (settings.maxBitrateMbps - 4).coerceIn(0, 56)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, p: Int, fromUser: Boolean) {
                    val mbps = p + 4
                    settingsBitrateLabel.text = "码率上限: $mbps Mbps"
                    if (fromUser) updateSettings(settings.copy(maxBitrateMbps = mbps))
                }
                override fun onStartTrackingTouch(sb: SeekBar?) = Unit
                override fun onStopTrackingTouch(sb: SeekBar?) = Unit
            })
        }
        videoCard.addView(settingsBitrateSeek, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(6) })

        // Latency cap slider 60..220 ms
        settingsDelayLabel = makeTabularText(this, "抖动延迟上限: ${settings.maxVideoDelayMs} ms", 14f, UiColors.TEXT_PRIMARY)
        videoCard.addView(settingsDelayLabel, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(16) })
        settingsDelaySeek = SeekBar(this).apply {
            max = 160 // 60..220
            progress = (settings.maxVideoDelayMs - 60).coerceIn(0, 160)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, p: Int, fromUser: Boolean) {
                    val ms = p + 60
                    settingsDelayLabel.text = "抖动延迟上限: $ms ms"
                    if (fromUser) updateSettings(settings.copy(maxVideoDelayMs = ms))
                }
                override fun onStartTrackingTouch(sb: SeekBar?) = Unit
                override fun onStopTrackingTouch(sb: SeekBar?) = Unit
            })
        }
        videoCard.addView(settingsDelaySeek, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(6) })

        // Network Mode Auto / IPv4 / IPv6
        videoCard.addView(makeBodyLabel(this, "网络协议栈", 14f, UiColors.TEXT_PRIMARY), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(18) })
        val netRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val netModes = listOf(
            NetworkStackMode.AUTO to "自动双栈",
            NetworkStackMode.IPV4_ONLY to "仅 IPv4",
            NetworkStackMode.IPV6_ONLY to "仅 IPv6"
        )
        val netBtns = mutableListOf<Pair<Int, Button>>()
        netModes.forEach { (mode, label) ->
            val btn = Button(this).apply {
                text = label
                isAllCaps = false
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                minHeight = dp(40)
                minimumHeight = dp(40)
                setPadding(dp(16), dp(6), dp(16), dp(6))
                stateListAnimator = null
            }
            netBtns.add(mode to btn)
            netRow.addView(btn, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(10) })
        }
        fun refreshNetBtns() {
            netBtns.forEach { (mode, b) ->
                val active = settings.networkMode == mode
                b.setTextColor(if (active) UiColors.EMERALD_BRIGHT else UiColors.TEXT_SECONDARY)
                b.background = makeInteractiveDrawable(
                    this,
                    normalFill = if (active) UiColors.EMERALD_SOFT else UiColors.BG_ELEVATED,
                    pressedFill = UiColors.EMERALD_SOFT,
                    normalBorder = if (active) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE,
                    radiusDp = 10
                )
            }
        }
        netBtns.forEach { (mode, b) ->
            b.setOnClickListener {
                updateSettings(settings.copy(networkMode = mode))
                refreshNetBtns()
            }
        }
        refreshNetBtns()
        videoCard.addView(netRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(10) })

        makeSettingSwitchRow(videoCard, "立体声低延迟音频 (48kHz Opus → AAudio)", "关闭则回退单声道省带宽", settings.stereoAudio) {
            updateSettings(settings.copy(stereoAudio = it))
        }
        makeSettingSwitchRow(videoCard, "默认显示虚拟触控手柄", "串流时也可在顶部胶囊栏一键切换", settings.showVirtualGamepad) {
            updateSettings(settings.copy(showVirtualGamepad = it))
        }
        makeSettingSwitchRow(videoCard, "手柄双马达震动反馈", "接收 Xbox 游戏震动并驱动物理手柄马达", settings.hapticsEnabled) {
            updateSettings(settings.copy(hapticsEnabled = it))
        }

        leftCol.addView(videoCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        // Driving Guard & Runtime Info Card
        val runtimeCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(24), dp(18), dp(24), dp(18))
        }
        runtimeCard.addView(makeBodyLabel(this, "行车安全护栏与内核状态", 15f, UiColors.TEXT_PRIMARY).apply {
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        })
        settingsGuardStatusText = makeBodyLabel(this, "正在读取 car_restriction_state", 13.5f, UiColors.EMERALD_BRIGHT)
        runtimeCard.addView(settingsGuardStatusText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(8) })
        val nativeSummary = "RustCore JNI: ${if (XboxPadNative.isLoaded) "已加载" else "未加载"} · " +
            "内置加速节点: ${if (XboxPadNative.hasBuiltinIce()) "已封入" else "开源纯净模式"} · 硬件解码优先: OMX.mesa.video_decoder.avc"
        runtimeCard.addView(
            makeTabularText(this, nativeSummary, 12.5f, UiColors.TEXT_SECONDARY),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(6) }
        )

        val accountRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.START
        }
        settingsLogoutBtn = makeDangerButton(this, "退出微软账号") {
            authService.logout()
            consoles = emptyList()
            cloudGames = emptyList()
            updateAccountHeader()
            renderHomeConsoles()
            renderCloudGrid()
            Toast.makeText(this, "已清除本地微软登录凭证", Toast.LENGTH_SHORT).show()
        }
        accountRow.addView(settingsLogoutBtn)
        runtimeCard.addView(accountRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        leftCol.addView(runtimeCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        split.addView(leftCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.50f))

        // Right Column: Custom STUN/TURN + Real STUN RTT Health Check
        val rightCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(28), 0, 0, 0)
        }
        rightCol.addView(makeSectionHeading(this, "STUN / TURN 中继与网络体检"))

        val iceCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 14)
            setPadding(dp(24), dp(20), dp(24), dp(20))
        }

        // Built-in STUN/TURN Relay Penetration Status & Switch
        val hasBuiltIn = XboxPadNative.hasBuiltinIce()
        val builtinBanner = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = makeCardDrawable(
                this@MainActivity,
                fillColor = if (hasBuiltIn) UiColors.BG_ELEVATED else UiColors.BG_INPUT,
                borderColor = if (hasBuiltIn) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE,
                radiusDp = 12
            )
            setPadding(dp(18), dp(14), dp(18), dp(14))
        }
        val builtinInfoCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val builtinTitleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        builtinTitleRow.addView(TextView(this).apply {
            text = "内置公网中继穿透 (STUN/TURN)"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
        })
        builtinTitleRow.addView(
            makePillBadge(
                this,
                if (hasBuiltIn) "已封入双节点" else "开源模式",
                if (hasBuiltIn) UiColors.EMERALD_BRIGHT else UiColors.AMBER,
                if (hasBuiltIn) UiColors.EMERALD_SOFT else UiColors.AMBER_SOFT,
                if (hasBuiltIn) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE
            ),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(10) }
        )
        builtinInfoCol.addView(builtinTitleRow)
        builtinInfoCol.addView(
            makeBodyLabel(
                this,
                if (hasBuiltIn) {
                    "自定义地址留空即自动使用内置双节点，支持 UDP/TCP 跨网穿透与中继回退"
                } else {
                    "当前为开源纯净构建，如需跨网中继可在下方填写自定义 STUN/TURN 服务器"
                },
                12.5f,
                UiColors.TEXT_SECONDARY
            ),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(4) }
        )
        builtinBanner.addView(builtinInfoCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        val builtinSwitch = SwitchCompat(this).apply {
            isChecked = settings.useBuiltInRelay
            isEnabled = hasBuiltIn
            applyEmeraldSwitchColors(this)
            setOnCheckedChangeListener { _, checked ->
                updateSettings(settings.copy(useBuiltInRelay = checked))
                if (settings.customIceUrl.isBlank()) {
                    runNetworkStunProbe()
                }
            }
        }
        builtinBanner.addView(builtinSwitch, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginStart = dp(12) })
        iceCard.addView(builtinBanner, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(12) })

        val customUrlLabel = if (hasBuiltIn) {
            "自定义 STUN / TURN 地址（可选，留空自动使用内置双节点）"
        } else {
            "自定义 STUN / TURN 地址（可选，留空自动探测公网 STUN）"
        }
        iceUrlEdit = makeFormInput(iceCard, customUrlLabel, "例如 turn:host:3478 或 stun:host:3478", settings.customIceUrl, false)
        iceUserEdit = makeFormInput(iceCard, "TURN 用户名（可选）", "留空跳过认证", settings.customIceUser, false)
        icePassEdit = makeFormInput(iceCard, "TURN 凭据（可选）", "留空跳过认证", settings.customIcePass, true)

        val probeActionRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.START
        }
        probeActionRow.addView(makePrimaryButton(this, "开始网络体检 (STUN RTT)") {
            saveCustomIceFromInputs()
            runNetworkStunProbe()
        })
        probeActionRow.addView(
            makeSecondaryButton(this, "保存中继配置") {
                saveCustomIceFromInputs()
                Toast.makeText(this, "已保存 STUN / TURN 配置", Toast.LENGTH_SHORT).show()
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(12) }
        )
        iceCard.addView(probeActionRow, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(18) })

        stunProbeStatusText = makeBodyLabel(this, "点击上方按钮通过 RustCore 发送真实 RFC 5389 STUN 探测包测量延迟", 13.5f)
        iceCard.addView(stunProbeStatusText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(16) })

        stunProbeResultsContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        iceCard.addView(stunProbeResultsContainer, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(12) })

        rightCol.addView(iceCard, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        split.addView(rightCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 0.50f))
        scroll.addView(split)
        return scroll
    }

    private fun saveCustomIceFromInputs() {
        updateSettings(
            settings.copy(
                customIceUrl = iceUrlEdit.text.toString().trim(),
                customIceUser = iceUserEdit.text.toString().trim(),
                customIcePass = icePassEdit.text.toString().trim()
            )
        )
    }

    private fun runNetworkStunProbe() {
        if (stunProbing) return
        stunProbing = true
        stunProbeStatusText.text = "正在并发探测 STUN 节点延迟..."
        stunProbeResultsContainer.removeAllViews()
        uiScope.launch {
            try {
                val results = StreamSessionManager.probeRelayNodes(
                    customIceUrl = settings.customIceUrl,
                    useBuiltInRelay = settings.useBuiltInRelay
                )
                relayProbes = results
                val reachableCount = results.count { it.reachable }
                Log.i(TAG, "STUN probe completed: total=${results.size} reachable=$reachableCount results=$results")
                stunProbeStatusText.text = if (results.isEmpty()) {
                    "未返回可用节点，请检查网络连接"
                } else {
                    "探测完成：$reachableCount / ${results.size} 个节点可达"
                }
                renderStunProbeResults()
            } finally {
                stunProbing = false
            }
        }
    }

    private fun renderStunProbeResults() {
        stunProbeResultsContainer.removeAllViews()
        relayProbes.forEach { node ->
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = makeCardDrawable(this@MainActivity, UiColors.BG_ELEVATED, UiColors.BORDER_SUBTLE, 10)
                setPadding(dp(16), dp(12), dp(16), dp(12))
            }
            val locGroup = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val locText = TextView(this).apply {
                text = node.location
                setTextColor(UiColors.TEXT_PRIMARY)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
                typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
            }
            locGroup.addView(locText)

            val tagLabel = StreamSessionManager.relayNodeBadgeLabel(node.isBuiltIn)
            val tagPill = makePillBadge(
                this,
                tagLabel,
                if (node.isBuiltIn) UiColors.EMERALD_BRIGHT else UiColors.TEXT_SECONDARY,
                if (node.isBuiltIn) UiColors.EMERALD_SOFT else UiColors.BG_CANVAS,
                if (node.isBuiltIn) Color.parseColor("#1D4D3F") else UiColors.BORDER_SUBTLE
            ).apply {
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                setPadding(dp(10), dp(3), dp(10), dp(3))
            }
            locGroup.addView(tagPill, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(10) })

            row.addView(locGroup, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

            val proto = node.transport.ifBlank { "--" }
            val rttStr = if (node.reachable && node.rttMs > 0) "${node.rttMs} ms" else "超时"
            val rttColor = when {
                !node.reachable -> UiColors.RED
                node.rttMs <= 45 -> UiColors.EMERALD_BRIGHT
                node.rttMs <= 100 -> UiColors.AMBER
                else -> UiColors.RED
            }
            row.addView(
                makeTabularText(this, proto, 13f, UiColors.TEXT_SECONDARY),
                LinearLayout.LayoutParams(dp(52), LinearLayout.LayoutParams.WRAP_CONTENT)
            )
            row.addView(
                makeTabularText(this, rttStr, 15f, rttColor).apply {
                    gravity = Gravity.END
                    typeface = Typeface.MONOSPACE
                },
                LinearLayout.LayoutParams(dp(84), LinearLayout.LayoutParams.WRAP_CONTENT)
            )
            stunProbeResultsContainer.addView(row, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(8) })
        }
    }

    // ==================== Microsoft OAuth Device Code QR Modal ====================

    private fun buildLoginQrModal(): FrameLayout {
        val backdrop = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#E6060A0E"))
            visibility = View.GONE
            isClickable = true
            isFocusable = true
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = makeCardDrawable(this@MainActivity, UiColors.BG_SURFACE, UiColors.BORDER_SUBTLE, 20)
            setPadding(dp(40), dp(36), dp(40), dp(36))
        }

        // Left: High-contrast White-framed QR Code
        val qrFrame = FrameLayout(this).apply {
            background = makeCardDrawable(this@MainActivity, Color.WHITE, Color.WHITE, 16, 0)
            setPadding(dp(16), dp(16), dp(16), dp(16))
        }
        qrImageView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
        }
        qrFrame.addView(qrImageView, FrameLayout.LayoutParams(dp(300), dp(300)))
        card.addView(qrFrame)

        // Right: Pairing Code + Instructions + Actions
        val infoCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(36), 0, 0, 0)
        }
        infoCol.addView(makeSectionHeading(this, "手机扫码登录微软账号"))
        infoCol.addView(
            makeBodyLabel(this, "使用手机微信或相机扫描左侧二维码，打开微软授权页并输入下方 8 位设备码", 15f),
            LinearLayout.LayoutParams(dp(460), LinearLayout.LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(8)
            }
        )

        verifyUriText = makeTabularText(this, "https://www.microsoft.com/link", 15f, UiColors.EMERALD_BRIGHT)
        infoCol.addView(verifyUriText, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(18) })

        val codeBox = FrameLayout(this).apply {
            background = makeCardDrawable(this@MainActivity, UiColors.BG_CANVAS, Color.parseColor("#1D4D3F"), 14)
            setPadding(dp(24), dp(16), dp(24), dp(16))
        }
        userCodeText = TextView(this).apply {
            text = "---- ----"
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 40f)
            typeface = Typeface.MONOSPACE
            letterSpacing = 0.18f
            gravity = Gravity.CENTER
        }
        codeBox.addView(userCodeText, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT
        ))
        infoCol.addView(codeBox, LinearLayout.LayoutParams(
            dp(420),
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(14) })

        loginStatusText = makeBodyLabel(this, "正在向微软认证服务器请求设备码...", 14f, UiColors.TEXT_SECONDARY)
        infoCol.addView(loginStatusText, LinearLayout.LayoutParams(
            dp(460),
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(16) })

        // Right-aligned modal buttons: cancel on left, refresh on right
        val modalBtns = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
        }
        modalBtns.addView(makeSecondaryButton(this, "取消") {
            closeDeviceCodeLoginModal()
        })
        modalBtns.addView(
            makePrimaryButton(this, "重新获取") {
                startDeviceCodeFlow()
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(12) }
        )
        infoCol.addView(modalBtns, LinearLayout.LayoutParams(
            dp(420),
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(24) })

        card.addView(infoCol)
        backdrop.addView(card, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.WRAP_CONTENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        ))
        return backdrop
    }

    private fun openDeviceCodeLoginModal() {
        loginModalOverlay.visibility = View.VISIBLE
        loginModalOverlay.bringToFront()
        startDeviceCodeFlow()
    }

    private fun closeDeviceCodeLoginModal() {
        loginJob?.cancel()
        loginJob = null
        authService.cancelDeviceCodePolling()
        loginModalOverlay.visibility = View.GONE
    }

    private fun startDeviceCodeFlow() {
        loginJob?.cancel()
        authService.cancelDeviceCodePolling()
        userCodeText.text = "请求中..."
        qrImageView.setImageBitmap(null)
        loginStatusText.text = "正在连接 login.microsoftonline.com 获取设备码"

        loginJob = uiScope.launch {
            try {
                val info = authService.requestDeviceCode(settings.forceRegionIP)
                Log.i(TAG, "OAuth DeviceCode ready: userCode=${info.userCode} uri=${info.verificationUri} expiresIn=${info.expiresIn}")
                verifyUriText.text = info.verificationUri
                userCodeText.text = info.userCode
                val qrBitmap = QrCodeGenerator.generate(info.verificationUri, dp(300))
                if (qrBitmap != null) {
                    qrImageView.setImageBitmap(qrBitmap)
                }
                loginStatusText.text = "请扫码并输入配对码，正在等待手机端完成授权（有效期 ${info.expiresIn / 60} 分钟）"

                authService.pollForDeviceCodeToken(info, settings.forceRegionIP)
                loginStatusText.text = "授权成功，正在换取 Xbox Live 与串流凭证..."
                val snap = authService.getValidSessionSnapshot(true, settings.forceRegionIP, false)
                val tag = XboxHomeApi.fetchGamertag(snap.webToken)
                if (tag.isNotBlank()) {
                    store.saveGamertag(tag)
                }
                updateAccountHeader()
                closeDeviceCodeLoginModal()
                Toast.makeText(this@MainActivity, "微软账号登录成功", Toast.LENGTH_SHORT).show()
                refreshHomeConsoles(forceToken = false)
            } catch (e: Exception) {
                loginStatusText.text = e.message ?: "获取设备码失败，请点击重新获取"
            }
        }
    }

    // ==================== Helpers & Gamepad Navigation ====================

    private fun makeSettingSwitchRow(
        parent: LinearLayout,
        title: String,
        subtitle: String,
        initial: Boolean,
        onChanged: (Boolean) -> Unit
    ): SwitchCompat {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(10), 0, dp(10))
        }
        val textCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        textCol.addView(makeBodyLabel(this, title, 14.5f, UiColors.TEXT_PRIMARY))
        textCol.addView(makeBodyLabel(this, subtitle, 12.5f, UiColors.TEXT_MUTED))
        row.addView(textCol, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        val sw = SwitchCompat(this).apply {
            isChecked = initial
            applyEmeraldSwitchColors(this)
            setOnCheckedChangeListener { _, checked -> onChanged(checked) }
        }
        row.addView(sw)
        parent.addView(row)
        return sw
    }

    private fun makeFormInput(
        parent: LinearLayout,
        label: String,
        hintText: String,
        initial: String,
        isSecret: Boolean
    ): EditText {
        parent.addView(makeBodyLabel(this, label, 13.5f, UiColors.TEXT_PRIMARY), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(10) })
        val edit = EditText(this).apply {
            setText(initial)
            hint = hintText
            setHintTextColor(UiColors.TEXT_MUTED)
            setTextColor(UiColors.TEXT_PRIMARY)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
            isSingleLine = true
            inputType = if (isSecret) {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            } else {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            }
            background = makeCardDrawable(this@MainActivity, UiColors.BG_INPUT, UiColors.BORDER_SUBTLE, 10)
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        parent.addView(edit, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            dp(46)
        ).apply { topMargin = dp(6) })
        return edit
    }

    private fun updateSettings(next: AppSettings) {
        settings = next
        store.saveSettings(next)
        gamepadController.updateSettings(next)
    }

    private fun updateAccountHeader() {
        val loggedIn = authService.hasCachedLogin()
        val tag = store.loadGamertag()
        accountButton.text = if (loggedIn) {
            tag.ifBlank { "已登录 Xbox" }
        } else {
            "扫码登录"
        }
        settingsLogoutBtn.visibility = if (loggedIn) View.VISIBLE else View.GONE
    }

    private fun updateGuardBadges(state: Int, restricted: Boolean) {
        headerGuardBadge.text = if (restricted) "行车锁定 (状态 $state)" else "P 挡就绪 (状态 $state)"
        headerGuardBadge.setTextColor(if (restricted) Color.parseColor("#FCA5A5") else UiColors.EMERALD_BRIGHT)
        headerGuardBadge.background = makeCardDrawable(
            this,
            fillColor = if (restricted) UiColors.RED_SOFT else UiColors.EMERALD_SOFT,
            borderColor = if (restricted) Color.parseColor("#7F1D1D") else Color.parseColor("#1D4D3F"),
            radiusDp = 999
        )
        settingsGuardStatusText.text = DrivingRestrictionGuard.describeState(state)
        settingsGuardStatusText.setTextColor(if (restricted) Color.parseColor("#FCA5A5") else UiColors.EMERALD_BRIGHT)
    }

    private fun launchStream(streamType: String, sessionId: String, title: String, subtitle: String) {
        startActivity(
            Intent(this, StreamActivity::class.java)
                .putExtra(StreamActivity.EXTRA_STREAM_TYPE, streamType)
                .putExtra(StreamActivity.EXTRA_SESSION_ID, sessionId)
                .putExtra(StreamActivity.EXTRA_DISPLAY_TITLE, title)
                .putExtra(StreamActivity.EXTRA_SUBTITLE, subtitle)
        )
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (drivingGuard.isRestricted) {
            return true
        }
        // In Gamepad Diagnostics tab, capture ALL gamepad buttons live without stealing focus
        if (currentTab == TAB_GAMEPAD && loginModalOverlay.visibility != View.VISIBLE) {
            if (gamepadController.handleKeyEvent(event, diagnosticsMode = true)) {
                // Still allow LB/RB tab switch only when user taps tabs; keep raw LB/RB visible in diagnostics!
                return true
            }
        }
        // Global LB / RB tab navigation on other tabs
        if (event.action == KeyEvent.ACTION_DOWN && loginModalOverlay.visibility != View.VISIBLE) {
            if (event.keyCode == KeyEvent.KEYCODE_BUTTON_L1) {
                selectTab((currentTab + 3) % 4)
                return true
            }
            if (event.keyCode == KeyEvent.KEYCODE_BUTTON_R1) {
                selectTab((currentTab + 1) % 4)
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (drivingGuard.isRestricted) {
            return true
        }
        if (currentTab == TAB_GAMEPAD && loginModalOverlay.visibility != View.VISIBLE) {
            if (gamepadController.handleGenericMotionEvent(event, diagnosticsMode = true)) {
                return true
            }
        }
        return super.dispatchGenericMotionEvent(event)
    }

    companion object {
        private const val TAG = "XboxPadMain"
        private const val TAB_HOME = 0
        private const val TAB_CLOUD = 1
        private const val TAB_GAMEPAD = 2
        private const val TAB_SETTINGS = 3

        const val EXTRA_INITIAL_TAB = "initial_tab"
        const val EXTRA_AUTO_LOGIN_QR = "auto_login_qr"
        const val EXTRA_AUTO_PROBE_STUN = "auto_probe_stun"
        const val XKEY_PACKAGE_NAME = "com.lynkco.xkey"
    }
}
