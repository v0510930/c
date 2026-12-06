import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isShowingDeviceSetup = false
    @State private var isReplayingOnboarding = false
    @State private var isConfirmingReset = false
    @State private var resetError: String?
    @State private var expandedGroups: Set<SettingsPanel> = [.device]
    @AppStorage(GlobalPlaceSearch.storageKey) private var globalSearchEndpoint = ""
    @AppStorage(CardStyleSettings.Key.liveActivityEnabled) private var liveActivityEnabled = true
    @AppStorage(WeatherSettings.enabledKey) private var weatherEnabled = true

    var body: some View {
        NavigationStack {
            Form {
                CollapsibleSection("外观", key: SettingsPanel.appearance, expanded: $expandedGroups) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("主题")
                            .font(.subheadline.weight(.medium))

                        themePicker
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("地图样式")
                            .font(.subheadline.weight(.medium))

                        mapStylePicker
                    }
                    .padding(.vertical, 4)

                    NavigationLink {
                        DockSettingsView()
                    } label: {
                        Label("侧边栏", systemImage: "sidebar.right")
                    }
                }

                CollapsibleSection("天气", key: SettingsPanel.weather, expanded: $expandedGroups) {
                    Toggle(isOn: $weatherEnabled) {
                        Label("天气角标", systemImage: "cloud.sun")
                    }

                    SettingsFootnote("在首页顶部显示当前定位处的天气，长按看详情。模拟时显示模拟位置的天气。数据来自 Open-Meteo，开启后发送位置（约 1 公里精度）。")
                }

                CollapsibleSection("设备", key: SettingsPanel.device, expanded: $expandedGroups) {
                    NavigationLink {
                        ConnectionHealthView()
                            .environment(appModel)
                    } label: {
                        HStack {
                            Label("连接状态", systemImage: "stethoscope")
                            Spacer()
                            Text(connectionSummary)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !appModel.virtualPathAvailable {
                        Button {
                            isShowingDeviceSetup = true
                        } label: {
                            Label {
                                pairingConnectionLabel
                            } icon: {
                                Image(systemName: "iphone.and.arrow.forward")
                            }
                        }
                        .foregroundStyle(.primary)

                        // 隧道扩展只存在于企业签名版本里，标准版不显示这一项。
                        if LocalTunnelController.isBundled {
                            NavigationLink {
                                LocalTunnelView()
                            } label: {
                                Label("本机隧道", systemImage: "point.forward.to.point.capsulepath")
                            }
                        } else {
                            tunnelSourceRow
                        }
                    }
                }

                CollapsibleSection("位置模拟", key: SettingsPanel.simulation, expanded: $expandedGroups) {
                    Picker(selection: jitterBinding) {
                        ForEach(LocationJitter.availableRadii, id: \.self) { radius in
                            Text(LocationJitter.title(forRadius: radius)).tag(radius)
                        }
                    } label: {
                        Label("位置扰动", systemImage: "dot.radiowaves.left.and.right")
                    }

                    Toggle(isOn: keepAliveBinding) {
                        Label("后台维持移动", systemImage: "waveform")
                    }

                    SettingsFootnote("位置扰动：叠加随机偏移使轨迹接近真机漂移，精确落点时关闭。\n\n后台维持移动：路径模拟与摇杆切后台会暂停；开启后播放静音音频保活，略增耗电。固定位置不受影响。")

                    if appModel.virtualPathAvailable {
                        Toggle(isOn: navigationSubscriptionBinding) {
                            Label("导航级定位", systemImage: "location.fill")
                        }

                        SettingsFootnote("仅不配对方案有效。开启后会请求导航级定位，帮助系统采用模拟位置，但更耗电。下次开始模拟时生效。")
                    }
                }

                CollapsibleSection("灵动岛与锁屏", key: SettingsPanel.liveActivity, expanded: $expandedGroups) {
                    Toggle(isOn: $liveActivityEnabled) {
                        Label("灵动岛 / 锁屏卡片", systemImage: "lock.iphone")
                    }

                    if liveActivityEnabled {
                        NavigationLink {
                            CardStyleSettingsView()
                        } label: {
                            Label("卡片外观", systemImage: "paintpalette")
                        }
                    }

                    SettingsFootnote("模拟时锁屏与灵动岛显示卡片，提供「恢复真实位置」。关闭后不显示卡片，保活与定位不受影响。")
                }

                CollapsibleSection("隐私", key: SettingsPanel.privacy, expanded: $expandedGroups) {
                    Toggle(
                        "共享匿名使用统计",
                        isOn: anonymousUsageStatisticsBinding
                    )

                    NavigationLink {
                        UsageStatisticsPrivacyView()
                    } label: {
                        Label("共享内容", systemImage: "hand.raised.fill")
                    }

                    SettingsFootnote("可选，默认关闭。用于估算参与安装的活跃度。绝不包含位置、搜索和配对数据。")
                }

                CollapsibleSection("全球搜索服务", key: SettingsPanel.search, expanded: $expandedGroups) {
                    TextField(
                        GlobalPlaceSearch.defaultEndpoint,
                        text: $globalSearchEndpoint
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout)

                    Link(destination: URL(string: "https://github.com/ios151/wloc")!) {
                        Label("Worker 源码与部署教程", systemImage: "chevron.left.forwardslash.chevron.right")
                    }

                    if !globalSearchEndpoint.trimmingCharacters(in: .whitespaces).isEmpty {
                        Button("恢复默认地址") {
                            globalSearchEndpoint = ""
                        }
                    }

                    SettingsFootnote("搜索境外地点（搜索框的地球开关）默认走内置服务，上方灰字即默认地址。若搜索频繁失败或请求受限，可照上方链接里的说明自己部署 Worker，再把它的 /api/search 地址填在这里；留空即恢复内置默认。")
                }

                CollapsibleSection("关于", key: SettingsPanel.about, expanded: $expandedGroups) {
                    NavigationLink {
                        AboutRoamControlView()
                    } label: {
                        Label("关于 wloc", systemImage: "info.circle")
                    }

                    LabeledContent("版本", value: versionText)
                    LabeledContent("构建号", value: buildNumberText)
                    LabeledContent("构建时间", value: buildDateText)
                    LabeledContent("应用标识", value: bundleIdentifierText)
                        .textSelection(.enabled)

                    Button {
                        isReplayingOnboarding = true
                    } label: {
                        Label("重看介绍", systemImage: "sparkles")
                    }
                    .foregroundStyle(.primary)

                    Button("重置 wloc", role: .destructive) {
                        isConfirmingReset = true
                    }

                    SettingsFootnote("此操作会清除配对记录和本地应用设置，并重新显示引导流程。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(preferredColorScheme)
        .sheet(isPresented: $isShowingDeviceSetup) {
            PairingSetupView()
                .environment(appModel)
        }
        .fullScreenCover(isPresented: $isReplayingOnboarding) {
            OnboardingView(isReplay: true)
                .environment(appModel)
        }
        .confirmationDialog(
            "确定重置 wloc？",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible
        ) {
            Button("重置应用", role: .destructive) {
                Task { await resetApp() }
            }
        } message: {
            Text("你的配对记录和本地选择将被移除，你将返回欢迎界面。")
        }
        .alert("重置未能完成", isPresented: isShowingResetError) {
            Button("好", role: .cancel) {
                resetError = nil
            }
        } message: {
            Text(resetError ?? "请重试。")
        }
    }

    private var connectionSummary: String {
        appModel.virtualPathAvailable ? "虚拟外设可用" : connectionLabel
    }

    private var connectionLabel: String {
        switch appModel.connectionState {
        case .notConfigured: "未配对"
        case .ready: "就绪"
        case .connecting: "正在连接"
        case .active: "已激活"
        case .failed: "有问题"
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appModel.appearance {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { appModel.appearance },
            set: appModel.setAppearance
        )
    }

    @ViewBuilder
    private var themePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("主题", selection: appearanceBinding) {
                ForEach(AppAppearance.allCases) { appearance in
                    Label(appearance.title, systemImage: appearance.systemImage)
                        .tag(appearance)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker("主题", selection: appearanceBinding) {
                ForEach(AppAppearance.allCases) { appearance in
                    Label(appearance.title, systemImage: appearance.systemImage)
                        .tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    /// 隧道来源。两种来源只差一件事：找不到设备时要不要切到 LocalDevVPN 去开隧道。
    /// 用 Egern、ClashMi 一类代理提供隧道的人不需要那次跳转——代理本来就在跑，
    /// 跳过去只会跳到一个没装的应用，或者让人去装一个根本不需要的东西。
    @ViewBuilder
    private var tunnelSourceRow: some View {
        Picker(selection: tunnelSourceBinding) {
            ForEach(ExternalTunnelSource.allCases) { source in
                Text(source.title).tag(source)
            }
        } label: {
            Label("隧道来源", systemImage: "point.forward.to.point.capsulepath")
        }

        Text(appModel.externalTunnelSource.detail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var tunnelSourceBinding: Binding<ExternalTunnelSource> {
        Binding(
            get: { appModel.externalTunnelSource },
            set: { appModel.setExternalTunnelSource($0) }
        )
    }

    @ViewBuilder
    private var mapStylePicker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Picker("地图样式", selection: mapStyleBinding) {
                ForEach(MapDisplayStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.menu)
        } else {
            Picker("地图样式", selection: mapStyleBinding) {
                ForEach(MapDisplayStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var jitterBinding: Binding<Double> {
        Binding(
            get: { appModel.locationJitterRadius },
            set: { appModel.setLocationJitterRadius($0) }
        )
    }

    private var keepAliveBinding: Binding<Bool> {
        Binding(
            get: { appModel.keepsAliveInBackground },
            set: { appModel.setKeepsAliveInBackground($0) }
        )
    }

    private var navigationSubscriptionBinding: Binding<Bool> {
        Binding(
            get: { appModel.navigationSubscriptionEnabled },
            set: { appModel.setNavigationSubscriptionEnabled($0) }
        )
    }

    @ViewBuilder
    private var pairingConnectionLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 3) {
                Text("配对与连接")
                Text(connectionLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack {
                Text("配对与连接")
                Spacer()
                Text(connectionLabel)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var mapStyleBinding: Binding<MapDisplayStyle> {
        Binding(
            get: { appModel.mapDisplayStyle },
            set: appModel.setMapDisplayStyle
        )
    }

    private var anonymousUsageStatisticsBinding: Binding<Bool> {
        Binding(
            get: { appModel.sharesAnonymousUsageStatistics },
            set: appModel.setSharesAnonymousUsageStatistics
        )
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return version ?? "1.0"
    }

    /// 自签安装会改写应用标识，排查配对与后台任务问题时需要看它的实际值。
    private var bundleIdentifierText: String {
        Bundle.main.bundleIdentifier ?? "未知"
    }

    private var buildNumberText: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build ?? "未知"
    }

    private var buildDateText: String {
        if
            let timestamp = Bundle.main.object(
                forInfoDictionaryKey: "RoamControlBuildTimestamp"
            ) as? String,
            let buildDate = ISO8601DateFormatter().date(from: timestamp)
        {
            return buildDate.formatted(date: .abbreviated, time: .shortened)
        }

        guard
            let executableURL = Bundle.main.executableURL,
            let values = try? executableURL.resourceValues(forKeys: [.contentModificationDateKey]),
            let buildDate = values.contentModificationDate
        else { return "未知" }

        return buildDate.formatted(date: .abbreviated, time: .shortened)
    }

    private var isShowingResetError: Binding<Bool> {
        Binding(
            get: { resetError != nil },
            set: { if !$0 { resetError = nil } }
        )
    }

    @MainActor
    private func resetApp() async {
        do {
            try await appModel.resetApp()
            dismiss()
        } catch {
            resetError = error.localizedDescription
        }
    }
}

private enum SettingsPanel: Hashable {
    case appearance, weather, device, simulation, liveActivity, privacy, search, about
}

#Preview {
    SettingsView()
        .environment(AppModel())
}
