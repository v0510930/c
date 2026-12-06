import SwiftUI

struct ConnectionHealthView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var diagnostics = ConnectionDiagnosticsCoordinator()
    @State private var isShowingDeviceSetup = false
    @State private var expandedSections: Set<HealthSection> = [.status]

    /// 隧道版自己提供隧道，标准版靠 LocalDevVPN，这一页的称呼与帮助入口随之不同。
    private let provider = TunnelProvider.current

    var body: some View {
        List {
            CollapsibleSection("连接状态", key: HealthSection.status, expanded: $expandedSections) {
                healthRow(
                    title: "虚拟外设",
                    value: appModel.virtualPathAvailable ? "可用" : "不可用",
                    symbol: appModel.virtualPathAvailable ? "checkmark.circle.fill" : "exclamationmark.circle",
                    color: appModel.virtualPathAvailable ? .green : .orange
                )

                if !appModel.virtualPathAvailable {
                    healthRow(
                        title: "配对",
                        value: pairingValue,
                        symbol: pairingSymbol,
                        color: pairingColor
                    )

                    healthRow(
                        title: provider.name,
                        value: localDevVPNValue,
                        symbol: localDevVPNSymbol,
                        color: localDevVPNColor
                    )
                }

                healthRow(
                    title: "位置会话",
                    value: sessionValue,
                    symbol: sessionSymbol,
                    color: sessionColor
                )
            }

            CollapsibleSection("当前位置", key: HealthSection.location, expanded: $expandedSections) {
                LabeledContent("地点", value: activeTarget?.name ?? "无")
                LabeledContent("坐标", value: coordinatesValue)

                if let activeTarget, !activeTarget.subtitle.isEmpty {
                    LabeledContent("区域", value: activeTarget.subtitle)
                }
            }

            if !appModel.virtualPathAvailable {
                CollapsibleSection("连接检查", key: HealthSection.check, expanded: $expandedSections) {
                    Button {
                        Task { await runConnectionCheck() }
                    } label: {
                        HStack {
                            Label("运行连接检查", systemImage: "stethoscope")
                            Spacer()
                            if diagnostics.state == .running {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(diagnostics.state == .running)

                    if let resultMessage {
                        Label(resultMessage, systemImage: resultSymbol)
                            .font(.subheadline)
                            .foregroundStyle(resultColor)
                    }

                    if let lastChecked = diagnostics.lastChecked {
                        LabeledContent(
                            "上次检查",
                            value: lastChecked.formatted(date: .omitted, time: .shortened)
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    SettingsFootnote("此项会检查已保存的配对记录，以及配对的 iPhone 是否可通过\(provider.inlineName)发现。它绝不会启动、更改或停止你的位置。")
                }
            }

            CollapsibleSection("分享诊断", key: HealthSection.share, expanded: $expandedSections) {
                ShareLink(
                    item: diagnosticsText,
                    subject: Text("wloc 诊断信息")
                ) {
                    Label("分享诊断信息", systemImage: "square.and.arrow.up")
                }

                SettingsFootnote("报告不包含配对密钥或 PIN 码。")
            }

            if !appModel.virtualPathAvailable {
                CollapsibleSection("帮助", key: HealthSection.help, expanded: $expandedSections) {
                    Button {
                        isShowingDeviceSetup = true
                    } label: {
                        Label("配对与连接", systemImage: "iphone.and.arrow.forward")
                    }
                    .foregroundStyle(.primary)

                    // 隧道版自带隧道，不必引导用户去装 LocalDevVPN。
                    if provider == .localDevVPN {
                        Link(destination: appModel.localDevVPNInstallURL) {
                            Label("在 App Store 中打开 LocalDevVPN", systemImage: "arrow.up.right.square")
                        }
                    } else {
                        NavigationLink {
                            LocalTunnelView()
                        } label: {
                            Label("本机隧道", systemImage: "point.forward.to.point.capsulepath")
                        }
                    }
                }
            }
        }
        .navigationTitle("连接状态")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            diagnostics.cancel()
        }
        .sheet(isPresented: $isShowingDeviceSetup) {
            PairingSetupView()
                .environment(appModel)
        }
    }

    private var activeTarget: LocationTarget? {
        if case .active(let target) = appModel.deviceSession.phase {
            return target
        }
        return nil
    }

    private var coordinatesValue: String {
        guard let activeTarget else { return "无" }
        return String(format: "%.5f, %.5f", activeTarget.latitude, activeTarget.longitude)
    }

    private var pairingValue: String {
        switch appModel.pairingStatus {
        case .checking: "正在检查"
        case .importing: "正在导入"
        case .notPaired: "未配对"
        case .paired: "就绪"
        case .failed: "有问题"
        }
    }

    private var pairingSymbol: String {
        switch appModel.pairingStatus {
        case .checking, .importing: "arrow.triangle.2.circlepath"
        case .notPaired: "exclamationmark.circle"
        case .paired: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        }
    }

    private var pairingColor: Color {
        switch appModel.pairingStatus {
        case .checking, .importing: .blue
        case .notPaired: .orange
        case .paired: .green
        case .failed: .red
        }
    }

    private var localDevVPNValue: String {
        switch diagnostics.state {
        case .notRun:
            if case .active = appModel.deviceSession.phase { return "已连接" }
            return "未检查"
        case .running: return "正在检查"
        case .passed: return "可达"
        case .failed: return "不可达"
        }
    }

    private var localDevVPNSymbol: String {
        switch diagnostics.state {
        case .notRun:
            if case .active = appModel.deviceSession.phase { return "checkmark.circle.fill" }
            return "questionmark.circle"
        case .running: return "arrow.triangle.2.circlepath"
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private var localDevVPNColor: Color {
        switch diagnostics.state {
        case .notRun:
            if case .active = appModel.deviceSession.phase { return .green }
            return .secondary
        case .running: return .blue
        case .passed: return .green
        case .failed: return .red
        }
    }

    private var sessionValue: String {
        switch appModel.deviceSession.phase {
        case .idle: "未激活"
        case .openingTunnel: provider.preparingStatus
        case .discovering: "正在查找这台 iPhone"
        case .connecting: "正在连接"
        case .active: "已激活"
        case .stopping: "正在停止"
        case .failed(let message): message.isEmpty ? "失败" : message
        }
    }

    private var sessionSymbol: String {
        switch appModel.deviceSession.phase {
        case .idle: "pause.circle"
        case .openingTunnel, .discovering, .connecting: "arrow.triangle.2.circlepath"
        case .active: "location.circle.fill"
        case .stopping: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var sessionColor: Color {
        switch appModel.deviceSession.phase {
        case .idle: .secondary
        case .openingTunnel, .discovering, .connecting, .stopping: .blue
        case .active: .green
        case .failed: .red
        }
    }

    private var resultMessage: String? {
        switch diagnostics.state {
        case .notRun, .running: nil
        case .passed(let message), .failed(let message): message
        }
    }

    private var resultSymbol: String {
        switch diagnostics.state {
        case .passed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .notRun, .running: "circle"
        }
    }

    private var resultColor: Color {
        switch diagnostics.state {
        case .passed: .green
        case .failed: .red
        case .notRun, .running: .secondary
        }
    }

    private func healthRow(
        title: String,
        value: String,
        symbol: String,
        color: Color
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: symbol)
                        .foregroundStyle(color)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                        Text(value)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .foregroundStyle(color)
                        .frame(width: 22)
                    Text(title)
                    Spacer()
                    Text(value)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
    }

    @MainActor
    private func runConnectionCheck() async {
        do {
            let pairingRecord = try await appModel.pairingService.pairingRecordData()
            diagnostics.run(
                pairingRecord: pairingRecord,
                sessionPhase: appModel.deviceSession.phase
            )
        } catch {
            diagnostics.run(pairingRecord: nil, sessionPhase: appModel.deviceSession.phase)
        }
    }

    private var diagnosticsText: String {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        let checked = diagnostics.lastChecked?.formatted(date: .numeric, time: .standard) ?? "未运行"

        return """
        wloc 诊断信息
        生成时间：\(Date().formatted(date: .numeric, time: .standard))
        应用版本：\(appVersion) (\(build))
        系统版本：\(UIDevice.current.systemVersion)
        虚拟外设：\(appModel.virtualPathAvailable ? "可用" : "不可用")
        MFi 凭据：\(appModel.mfiLoadError ?? "已加载")
        配对状态：\(pairingValue)
        \(provider.name)：\(localDevVPNValue)
        会话状态：\(sessionValue)
        当前地点：\(activeTarget?.name ?? "无")
        坐标：\(coordinatesValue)
        上次连接检查：\(checked)
        检查结果：\(diagnosticResultText)
        外观：\(appModel.appearance.title)
        地图样式：\(appModel.mapDisplayStyle.title)
        """
    }

    private var diagnosticResultText: String {
        switch diagnostics.state {
        case .notRun: "未运行"
        case .running: "正在检查"
        case .passed(let message): "通过 — \(message)"
        case .failed(let message): "失败 — \(message)"
        }
    }
}

private enum HealthSection: Hashable {
    case status, location, check, share, help
}

#Preview {
    NavigationStack {
        ConnectionHealthView()
            .environment(AppModel())
    }
}
