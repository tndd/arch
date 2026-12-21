import SwiftUI

public struct SettingsView: View {
    @Bindable public var store: BrowserStore
    @State private var installedFonts: (curated: [String], others: [String]) = AppearanceSettings.installedFontFamilies()

    public init(store: BrowserStore) {
        self.store = store
    }

    public var body: some View {
        TabView {
            appearanceTab
                .tabItem {
                    Label("Appearance", systemImage: "paintbrush")
                }

            translationTab
                .tabItem {
                    Label("Translation", systemImage: "translate")
                }

            powerTab
                .tabItem {
                    Label("Power", systemImage: "leaf.fill")
                }

            BitwardenSettingsTabView(store: store)
                .tabItem {
                    Label("Bitwarden", systemImage: "key.fill")
                }

            ExperimentalSettingsTabView(store: store)
                .tabItem {
                    Label("Experimental", systemImage: "cpu")
                }

            ScrollView {
                AdBlockPopoverView(store: store)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .tabItem {
                Label("Ad Blocker", systemImage: "shield.lefthalf.filled")
            }

            ScrollView {
                DarkModePopoverView(store: store)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            .tabItem {
                Label("Dark Mode", systemImage: "moon.fill")
            }
        }
        .frame(width: 580, height: 560)
    }

    private var appearanceTab: some View {
        Form {
            Section("Browser UI Font") {
                Picker("UI Font Family", selection: Binding(
                    get: { store.appearanceSettings.uiFontFamily },
                    set: { family in store.updateAppearance { $0.uiFontFamily = family } }
                )) {
                    Text("System (SF Pro)").tag(AppearanceSettings.systemFontIdentifier)
                    Text("System Rounded").tag(AppearanceSettings.roundedSystemFontIdentifier)
                    if !installedFonts.curated.isEmpty {
                        Divider()
                        ForEach(installedFonts.curated, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    if !installedFonts.others.isEmpty {
                        Divider()
                        ForEach(installedFonts.others, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }

                Picker("UI Font Weight", selection: Binding(
                    get: { store.appearanceSettings.uiFontWeight },
                    set: { weight in store.updateAppearance { $0.uiFontWeight = weight } }
                )) {
                    ForEach(UIFontWeightPreference.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text("Preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Arch Browser — タブ・フォルダ表示")
                        .font(store.appearanceSettings.uiFont(size: CGFloat(store.appearanceSettings.sidebarFontSize), role: .emphasis))
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Sidebar Font Size")
                        Spacer()
                        Text("\(String(format: "%.1f", store.appearanceSettings.sidebarFontSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.sidebarFontSize },
                            set: { val in store.updateAppearance { $0.sidebarFontSize = val } }
                        ),
                        in: 11.0...20.0,
                        step: 0.5
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("UI Size")
                        Spacer()
                        Text("\(Int((store.appearanceSettings.uiScale * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.uiScale },
                            set: { val in store.updateAppearance { $0.uiScale = val } }
                        ),
                        in: 0.75...1.30,
                        step: 0.05
                    )
                }
            }

            Section("Web Page Typography") {
                Picker("Font Rendering", selection: Binding(
                    get: { store.appearanceSettings.webFontRendering },
                    set: { mode in store.updateAppearance { $0.webFontRendering = mode } }
                )) {
                    ForEach(WebFontRenderingMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text("Zen / Arc (Crisp) applies grayscale antialiasing (-webkit-font-smoothing: antialiased) so macOS WebKit text looks slender and sharp instead of overly bold.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Web Font Family", selection: Binding(
                    get: { store.appearanceSettings.webFontFamily },
                    set: { family in store.updateAppearance { $0.webFontFamily = family } }
                )) {
                    Text("Site Default").tag("")
                    Text("System (SF Pro)").tag(AppearanceSettings.webSystemFontIdentifier)
                    Text("System Rounded").tag(AppearanceSettings.roundedSystemFontIdentifier)
                    if !installedFonts.curated.isEmpty {
                        Divider()
                        ForEach(installedFonts.curated, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                    if !installedFonts.others.isEmpty {
                        Divider()
                        ForEach(installedFonts.others, id: \.self) { family in
                            Text(family).tag(family)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Default Page Zoom")
                        Spacer()
                        Text("\(Int((store.appearanceSettings.defaultPageZoom * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.defaultPageZoom },
                            set: { val in store.updateAppearance { $0.defaultPageZoom = val } }
                        ),
                        in: 0.50...2.00,
                        step: 0.05
                    )
                }
            }

            Section("Layout") {
                Picker("Favorites Columns", selection: Binding(
                    get: { store.appearanceSettings.favoriteColumns },
                    set: { cols in store.updateAppearance { $0.favoriteColumns = cols } }
                )) {
                    Text("2 Columns").tag(2)
                    Text("3 Columns").tag(3)
                    Text("4 Columns").tag(4)
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Window Frame Bezel")
                        Spacer()
                        Text("\(Int(store.appearanceSettings.bezelThickness.rounded())) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { store.appearanceSettings.bezelThickness },
                            set: { val in store.updateAppearance { $0.bezelThickness = val } }
                        ),
                        in: 3.0...10.0,
                        step: 1.0
                    )
                }

                Toggle("Floating Overlay Scrollbars", isOn: Binding(
                    get: { store.appearanceSettings.useOverlayScrollbars },
                    set: { enabled in store.updateAppearance { $0.useOverlayScrollbars = enabled } }
                ))
            }

            Section {
                HStack {
                    Spacer()
                    Button("Reset to Defaults") {
                        store.resetAppearanceToDefaults()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private var translationTab: some View {
        Form {
            Section("On-Device Translation") {
                Picker("Default Target Language", selection: Binding(
                    get: { store.translationSettings.targetLanguage },
                    set: { code in store.updateTranslationSettings { $0.targetLanguage = code } }
                )) {
                    ForEach(TranslationLanguageOption.supportedTargets) { lang in
                        Text(lang.displayName).tag(lang.code)
                    }
                }

                Picker("When Visiting Foreign Pages", selection: Binding(
                    get: { store.translationSettings.behavior },
                    set: { mode in store.updateTranslationSettings { $0.behavior = mode } }
                )) {
                    ForEach(TranslationBehavior.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Text(store.translationSettings.behavior.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Always Auto-Translate Sites") {
                let domains = Array(store.translationSettings.alwaysTranslateDomains).sorted()
                if domains.isEmpty {
                    Text("No sites configured yet. Use the gear icon in the translate popover on any site.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(domains, id: \.self) { domain in
                        HStack {
                            Text(domain)
                            Spacer()
                            Button("Remove") {
                                store.setSiteTranslationRule(.inheritDefault, forHost: domain)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }

            Section("Never Translate Sites") {
                let domains = Array(store.translationSettings.neverTranslateDomains).sorted()
                if domains.isEmpty {
                    Text("No excluded sites.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(domains, id: \.self) { domain in
                        HStack {
                            Text(domain)
                            Spacer()
                            Button("Remove") {
                                store.setSiteTranslationRule(.inheritDefault, forHost: domain)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.red)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }

    private var powerTab: some View {
        Form {
            Section("Battery & Background Tabs") {
                Toggle("Auto-Sleep Idle Background Tabs", isOn: Binding(
                    get: { store.powerSettings.autoSleepIdleTabs },
                    set: { enabled in store.updatePowerSettings { $0.autoSleepIdleTabs = enabled } }
                ))

                if store.powerSettings.autoSleepIdleTabs {
                    Picker("Sleep After Inactivity", selection: Binding(
                        get: { store.powerSettings.idleSleepMinutes },
                        set: { mins in store.updatePowerSettings { $0.idleSleepMinutes = mins } }
                    )) {
                        ForEach(PowerSettings.idleMinuteOptions, id: \.self) { mins in
                            Text("\(mins) minutes").tag(mins)
                        }
                    }
                }

                Toggle("Suspend Media in Background Tabs", isOn: Binding(
                    get: { store.powerSettings.pauseMediaInBackgroundTabs },
                    set: { enabled in store.updatePowerSettings { $0.pauseMediaInBackgroundTabs = enabled } }
                ))

                Toggle("Unload Tabs When Switching Spaces", isOn: Binding(
                    get: { store.powerSettings.sleepHiddenSpacesOnSwitch },
                    set: { enabled in store.updatePowerSettings { $0.sleepHiddenSpacesOnSwitch = enabled } }
                ))

                Toggle("Quit Arch When the Mac Sleeps", isOn: Binding(
                    get: { store.powerSettings.quitOnSystemSleep },
                    set: { enabled in store.updatePowerSettings { $0.quitOnSystemSleep = enabled } }
                ))

                Text("Tabs that are playing audio are never suspended or put to sleep, so YouTube or music keeps playing in background tabs. When the Mac sleeps, Arch quits (tabs are restored on next launch).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Behavior Log") {
                Toggle("Record Behavior Log (Strong History)", isOn: Binding(
                    get: { store.powerSettings.behaviorLogEnabled },
                    set: { enabled in store.updatePowerSettings { $0.behaviorLogEnabled = enabled } }
                ))

                Text("Records navigations, tab and Space lifecycle, audio and power decisions, and app milestones as a local append-only log (kept 14 days), so what each tab did can be lined up against battery data by time. Stored only on this Mac, never sent anywhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Active Memory Footprint") {
                HStack {
                    Text("WebViews Loaded in Memory")
                    Spacer()
                    Text("\(store.loadedTabIDs.count)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("Background Tabs Eligible to Sleep")
                    Spacer()
                    Text("\(store.backgroundLoadedTabCount)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("Sleep Background Tabs Now") {
                        store.sleepAllBackgroundTabs()
                    }
                    .disabled(store.backgroundLoadedTabCount == 0)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
    }
}

private struct ExperimentalSettingsTabView: View {
    @Bindable var store: BrowserStore
    @State private var probeEntries: [SPIProbeEntry] = []
    @State private var activeDiag: WebKitTabDiagnostics?
    @State private var isProbeExpanded: Bool = false

    private var spiEffective: Bool {
        store.experimentalSettings.masterSPIEnabled && !store.isSPISafeModeActive
    }

    var body: some View {
        Form {
            Section("Safety & Crash-Loop Watchdog") {
                if store.isSPISafeModeActive {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Safe Mode Active — Private SPIs Bypassed")
                                .font(.headline)
                            if let reason = store.spiSafeModeReason {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Button("Clear Safe Mode & Re-enable SPIs") {
                                store.resetSPISafeMode()
                                refreshDiagnostics()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                    }
                } else {
                    HStack {
                        Label("Watchdog Healthy (Hold Option at launch or pass --safe-mode for Safe Mode)", systemImage: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Enable Isolated WebKit Private SPIs", isOn: Binding(
                    get: { store.experimentalSettings.masterSPIEnabled },
                    set: { val in
                        store.updateExperimentalSettings { $0.masterSPIEnabled = val }
                        refreshDiagnostics()
                    }
                ))
                .disabled(store.isSPISafeModeActive)
            }

            Section("Deep Power & Rendering SPIs") {
                Picker("Inactive Tab Scheduling Policy", selection: Binding(
                    get: { store.experimentalSettings.inactiveSchedulingPolicy },
                    set: { val in store.updateExperimentalSettings { $0.inactiveSchedulingPolicy = val } }
                )) {
                    ForEach(InactiveSchedulingPolicyOption.allCases) { opt in
                        Text(opt.label).tag(opt)
                    }
                }

                Toggle("Escalating Hidden DOM Timer Throttling", isOn: Binding(
                    get: { store.experimentalSettings.enableEscalatingTimerThrottling },
                    set: { val in store.updateExperimentalSettings { $0.enableEscalatingTimerThrottling = val } }
                ))
                .disabled(!spiEffective)

                Toggle("RunningBoard NearSuspended Assertions", isOn: Binding(
                    get: { store.experimentalSettings.enableNearSuspendedAssertions },
                    set: { val in store.updateExperimentalSettings { $0.enableNearSuspendedAssertions = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Force Low-Power GPU for WebGL", isOn: Binding(
                    get: { store.experimentalSettings.enableLowPowerWebGL },
                    set: { val in store.updateExperimentalSettings { $0.enableLowPowerWebGL = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Block Invisible / Background Autoplay", isOn: Binding(
                    get: { store.experimentalSettings.enableInvisibleAutoplayBlock },
                    set: { val in store.updateExperimentalSettings { $0.enableInvisibleAutoplayBlock = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Disable Aggressive Offscreen Tile Retention", isOn: Binding(
                    get: { store.experimentalSettings.disableAggressiveTileRetention },
                    set: { val in store.updateExperimentalSettings { $0.disableAggressiveTileRetention = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Freeze CSS/Web Animations in Background Tabs", isOn: Binding(
                    get: { store.experimentalSettings.enableBackgroundAnimationFreeze },
                    set: { val in store.updateExperimentalSettings { $0.enableBackgroundAnimationFreeze = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Deep Page Suspend on Tab Switch (_suspendPage:)", isOn: Binding(
                    get: { store.experimentalSettings.enableDeepPageSuspend },
                    set: { val in store.updateExperimentalSettings { $0.enableDeepPageSuspend = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Cap Page Updates Near 60fps (OFF = 120Hz ProMotion)", isOn: Binding(
                    get: { store.experimentalSettings.prefer60FPS },
                    set: { val in store.updateExperimentalSettings { $0.prefer60FPS = val } }
                ))
                .disabled(!spiEffective)
            }

            Section("Live WebKit Debug HUDs") {
                Toggle("Resource Usage Overlay (CPU / RAM / FPS)", isOn: Binding(
                    get: { store.experimentalSettings.showResourceUsageOverlay },
                    set: { val in store.updateExperimentalSettings { $0.showResourceUsageOverlay = val } }
                ))
                .disabled(!spiEffective)

                Toggle("Compositing Borders & Repaint Counters", isOn: Binding(
                    get: { store.experimentalSettings.showCompositingBorders },
                    set: { val in store.updateExperimentalSettings { $0.showCompositingBorders = val } }
                ))
                .disabled(!spiEffective)

                HStack {
                    Button("Freeze Background Pages Now") {
                        Task {
                            _ = await store.suspendAllBackgroundTabsSPI()
                            refreshDiagnostics()
                        }
                    }
                    .disabled(!spiEffective || store.backgroundLoadedTabCount == 0)

                    Spacer()

                    Button("Refresh Diagnostics") {
                        refreshDiagnostics()
                    }
                }
            }

            Section("Active Tab Process Telemetry") {
                if let diag = activeDiag {
                    LabeledContent("WebContent PID", value: diag.webProcessPID > 0 ? "\(diag.webProcessPID)" : "N/A")
                    LabeledContent("GPU Process PID", value: diag.gpuProcessPID > 0 ? "\(diag.gpuProcessPID)" : "N/A")
                    LabeledContent("Process State", value: diag.processStateLabel)
                    LabeledContent("Suspended / Audio / SleepDisabler", value: "\(diag.isSuspended ? "Yes" : "No") / \(diag.isPlayingAudio ? "Playing" : "Silent") / \(diag.hasSleepDisabler ? "Active" : "None")")
                    LabeledContent("Layer Tree Commits", value: "\(diag.layerUpdateCount)")
                } else {
                    Text("No active loaded WebView.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                let availableCount = probeEntries.filter(\.isAvailable).count
                DisclosureGroup("Runtime SPI Probe (\(availableCount)/\(probeEntries.count) available)", isExpanded: $isProbeExpanded) {
                    ForEach(probeEntries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: entry.isAvailable ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(entry.isAvailable ? .green : .red)
                                .font(.system(size: 11))
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(entry.targetClass).\(entry.symbol)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(entry.note) — [\(entry.typeEncoding)]")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 4)
        .onAppear {
            refreshDiagnostics()
        }
    }

    private func refreshDiagnostics() {
        probeEntries = WebKitSPI.probeAllCapabilities()
        activeDiag = store.activeTabDiagnostics()
    }
}
