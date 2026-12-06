import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PairingSetupView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isImporting = false
    @State private var isConfirmingRemoval = false
    @State private var isShowingPathInput = false
    @State private var pathInputText = ""
    @State private var isExportingRecord = false
    @State private var pairingShareItem: PairingShareItem?
    @State private var exportToast: String?

    private let localDevVPNURL = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard
                    requirementsCard
                    privacyCard
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("设备设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $isImporting) {
            PairingFilePicker(allowedTypes: allowedPairingTypes) { url in
                Task { await appModel.importPairingRecord(from: url) }
            }
        }
        .sheet(item: $pairingShareItem) { item in
            PairingActivityView(url: item.url)
        }
        .alert("导出配对文件", isPresented: exportToastBinding) {
            Button("好", role: .cancel) { exportToast = nil }
        } message: {
            Text(exportToast ?? "")
        }
        .alert("粘贴配对文件内容", isPresented: $isShowingPathInput) {
            TextField("粘贴 .plist 文件的 XML 文本", text: $pathInputText)
            Button("导入") {
                let content = pathInputText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !content.isEmpty { importFromPlistString(content) }
                pathInputText = ""
            }
            Button("取消", role: .cancel) { pathInputText = "" }
        }
        .confirmationDialog(
            "确定移除此配对记录？",
            isPresented: $isConfirmingRemoval,
            titleVisibility: .visible
        ) {
            Button("移除配对", role: .destructive) {
                Task { await appModel.removePairingRecord() }
            }
        } message: {
            Text("wloc 需要一个新的 RPPairing 文件才能重新连接。")
        }
    }

    private var statusCard: some View {
        setupCard {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: statusSymbol)
                    .font(.title2)
                    .foregroundStyle(statusColor)
                    .frame(width: 32)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text(statusTitle)
                        .font(.headline)
                    Text(statusMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(statusTitle). \(statusMessage)")

            if case .paired(let summary) = appModel.pairingStatus {
                Divider()

                pairingDetail(title: "指纹", value: summary.fingerprint, monospaced: true)

                pairingDetail(
                    title: "添加时间",
                    value: summary.importedAt.formatted(date: .abbreviated, time: .shortened)
                )

                Button("替换配对文件") {
                    isImporting = true
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Menu {
                    Button {
                        exportPairingRecord(fileExtension: "mobiledevicepairing")
                    } label: {
                        Label("导出 .mobiledevicepairing", systemImage: "doc")
                    }
                    Button {
                        exportPairingRecord(fileExtension: "plist")
                    } label: {
                        Label("导出 .plist", systemImage: "doc.text")
                    }
                    Button {
                        copyPairingRecordAsText()
                    } label: {
                        Label("复制为文本（XML）", systemImage: "doc.on.clipboard")
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isExportingRecord {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text("导出配对文件")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isExportingRecord)

                Text("导出的内容含配对私钥，仅用于备份或迁移到你自己的设备（重装、重签后导回），别外传。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("移除配对", role: .destructive) {
                    isConfirmingRemoval = true
                }
                .frame(maxWidth: .infinity)
            } else {
                pairingProgress

                if appModel.onDevicePairing.isAvailableOnThisDevice {
                    if appModel.onDevicePairing.isRunning {
                        Button("取消配对", role: .cancel) {
                            appModel.cancelOnDevicePairing()
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    } else {
                        Button {
                            appModel.startOnDevicePairing(pinless: true)
                        } label: {
                            Label("无码配对", systemImage: "iphone.and.arrow.forward")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(isBusy)

                        Button {
                            appModel.startOnDevicePairing(pinless: false)
                        } label: {
                            Label("配对码配对", systemImage: "number")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(isBusy)
                    }
                } else {
                    Label("设备端配对需要你的真机 iPhone。", systemImage: "iphone")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button {
                    isImporting = true
                } label: {
                    Label("导入现有文件", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button {
                    if let str = UIPasteboard.general.string { importFromPlistString(str) }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)

                Button { isShowingPathInput = true } label: {
                    Label("粘贴文件内容", systemImage: "doc.text.below.ecg")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
        }
    }

    @ViewBuilder
    private var pairingProgress: some View {
        switch appModel.onDevicePairing.phase {
        case .idle, .success, .failed:
            EmptyView()

        case .preparing:
            Divider()
            Label {
                Text("正在准备安全配对会话…")
            } icon: {
                ProgressView()
            }
            .font(.subheadline)

        case .waitingForSettings:
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("在“设置”中完成")
                    .font(.subheadline.weight(.semibold))
                instructionRow("打开“设置 › 隐私与安全性 › 开发者模式”。")
                instructionRow("点按“与 wloc 配对”。")
                if appModel.onDevicePairing.usesPinlessPairing {
                    instructionRow("按系统提示确认即可，不需要输入六位配对码。")
                } else {
                    instructionRow("系统会先要求输入密码：直接填这台 iPhone 的锁屏密码，不用等配对码。")
                    instructionRow("输完后灵动岛会显示六位配对码（wloc 里也有），在“设置”提示时输入它。")
                }
            }

        case .showingPIN(let pin):
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("在“设置”中输入此代码")
                    .font(.subheadline.weight(.semibold))
                Text(pin.map(String.init).joined(separator: " "))
                    .font(.largeTitle.weight(.semibold))
                    .fontDesign(.rounded)
                    .monospacedDigit()
                    .foregroundStyle(.blue)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .accessibilityLabel("配对代码 \(pin)")
                Text("该代码在这台 iPhone 上生成，并随本次配对尝试失效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .storing:
            Divider()
            Label {
                Text("正在将配对记录安全存入钥匙串…")
            } icon: {
                ProgressView()
            }
            .font(.subheadline)

        case .cancelling:
            Divider()
            Label {
                Text("正在停止配对…")
            } icon: {
                ProgressView()
            }
            .font(.subheadline)
        }
    }

    private var requirementsCard: some View {
        setupCard {
            Text("连接前须知")
                .font(.headline)

            requirementRow(number: "1", text: "在此配对这台 iPhone，或导入其已有的 RPPairing 文件。")
            requirementRow(number: "2", text: TunnelProvider.current.setupStepText)
            requirementRow(number: "3", text: "请在 iPhone 上保持开发者模式为开启状态。")

            // 隧道版自带隧道，不必引导用户去装 LocalDevVPN。
            if TunnelProvider.current == .localDevVPN {
                Link(destination: localDevVPNURL) {
                    Label("查看 LocalDevVPN", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            Text("iOS 27 支持全新的设备端配对。模拟器可以测试此界面，但苹果仅在真机 iPhone 上开放真实握手。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var privacyCard: some View {
        setupCard {
            Label("已安全存储", systemImage: "lock.shield")
                .font(.headline)
                .foregroundStyle(.green)

            Text("配对记录在这台 iPhone 上生成或校验，并仅存储于其钥匙串中。wloc 不会上传它。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func setupCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14, content: content)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func requirementRow(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.blue, in: Circle())

            Text(text)
                .font(.subheadline)
                .padding(.top, 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(number) 步。\(text)")
    }

    private func instructionRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.blue)
                .padding(.top, 3)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private func pairingDetail(
        title: String,
        value: String,
        monospaced: Bool = false
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .foregroundStyle(.secondary)
                    Text(value)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(monospaced ? .caption.monospaced() : .caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LabeledContent(title, value: value)
                    .font(monospaced ? .caption.monospaced() : .caption)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)")
    }

    private var allowedPairingTypes: [UTType] {
        var types: [UTType] = [.propertyList]
        if let mobileDevicePairing = UTType(filenameExtension: "mobiledevicepairing") {
            types.append(mobileDevicePairing)
        }
        return types
    }

    private var isBusy: Bool {
        appModel.pairingStatus == .checking
            || appModel.pairingStatus == .importing
            || appModel.onDevicePairing.isRunning
    }

    private var statusSymbol: String {
        switch appModel.onDevicePairing.phase {
        case .preparing, .waitingForSettings, .showingPIN, .storing, .cancelling:
            return "iphone.radiowaves.left.and.right"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .idle, .success:
            break
        }

        switch appModel.pairingStatus {
        case .checking, .importing: return "arrow.triangle.2.circlepath"
        case .notPaired: return "iphone.badge.exclamationmark"
        case .paired: return "checkmark.shield.fill"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch appModel.onDevicePairing.phase {
        case .preparing, .waitingForSettings, .showingPIN, .storing, .cancelling:
            return .blue
        case .failed:
            return .red
        case .idle, .success:
            break
        }

        switch appModel.pairingStatus {
        case .checking, .importing: return .blue
        case .notPaired: return .orange
        case .paired: return .green
        case .failed: return .red
        }
    }

    private var statusTitle: String {
        switch appModel.onDevicePairing.phase {
        case .preparing: return "正在准备配对"
        case .waitingForSettings: return "已在“设置”中就绪"
        case .showingPIN: return "配对代码已就绪"
        case .storing: return "正在完成配对"
        case .cancelling: return "正在停止配对"
        case .failed: return "配对出现问题"
        case .idle, .success: break
        }

        switch appModel.pairingStatus {
        case .checking: return "正在检查这台 iPhone"
        case .importing: return "正在检查配对文件"
        case .notPaired: return "需要配对"
        case .paired: return "配对文件已就绪"
        case .failed: return "配对出现问题"
        }
    }

    private var statusMessage: String {
        switch appModel.onDevicePairing.phase {
        case .preparing:
            return "正在这台 iPhone 上启动专用会话。"
        case .waitingForSettings:
            return "iOS 配对界面已能看到 wloc。"
        case .showingPIN:
            return "在“设置”中输入六位数代码以确认。"
        case .storing:
            return "握手成功，正在安全保存其密钥。"
        case .cancelling:
            return "正在关闭本地会话与广播。"
        case .failed(let message):
            return message
        case .idle, .success:
            break
        }

        switch appModel.pairingStatus {
        case .checking:
            return "正在查找安全存储的配对记录。"
        case .importing:
            return "正在校验记录及其密钥。"
        case .notPaired:
            return appModel.onDevicePairing.isAvailableOnThisDevice
                ? "在这台 iPhone 上安全创建配对，或导入已有文件。"
                : "连接你的真机 iPhone 以创建配对，或导入已有文件。"
        case .paired:
            return "当\(TunnelProvider.current.inlineName)连接后，wloc 即可使用此记录。"
        case .failed(let message):
            return message
        }
    }
    private func importFromPlistString(_ str: String) {
        guard let data = str.data(using: .utf8),
              (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil
        else { return }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cb_pairing_\(Int(Date().timeIntervalSince1970)).plist")
        try? data.write(to: tmp)
        Task { await appModel.importPairingRecord(from: tmp) }
    }

    private func exportPairingRecord(fileExtension ext: String) {
        guard !isExportingRecord else { return }
        isExportingRecord = true
        Task {
            defer { isExportingRecord = false }
            guard let data = await appModel.exportablePairingRecord() else {
                exportToast = "没有可导出的配对记录。"
                return
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("wloc-pairing.\(ext)")
            do {
                try data.write(to: url, options: .atomic)
                pairingShareItem = PairingShareItem(url: url)
            } catch {
                exportToast = "写入临时文件失败，请重试。"
            }
        }
    }

    /// 导出成文本（XML plist），配合导入里的「从剪贴板粘贴」迁移，不必走文件。
    private func copyPairingRecordAsText() {
        guard !isExportingRecord else { return }
        isExportingRecord = true
        Task {
            defer { isExportingRecord = false }
            guard let data = await appModel.exportablePairingRecord() else {
                exportToast = "没有可导出的配对记录。"
                return
            }
            guard let xml = Self.xmlPlistString(from: data) else {
                exportToast = "无法转换为文本格式。"
                return
            }
            UIPasteboard.general.string = xml
            exportToast = "已复制为文本到剪贴板，可在另一台设备用「从剪贴板粘贴」导入。"
        }
    }

    /// 配对记录可能是二进制 plist，转成 XML 文本才能复制粘贴。
    private static func xmlPlistString(from data: Data) -> String? {
        guard
            let object = try? PropertyListSerialization.propertyList(from: data, format: nil),
            let xml = try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        else { return nil }
        return String(data: xml, encoding: .utf8)
    }

    private var exportToastBinding: Binding<Bool> {
        Binding(get: { exportToast != nil }, set: { if !$0 { exportToast = nil } })
    }
}

/// 分享项：包一层让 URL 满足 Identifiable，供 .sheet(item:) 使用。
private struct PairingShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板（存到文件、AirDrop 等）。
private struct PairingActivityView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

#Preview {
    PairingSetupView()
        .environment(AppModel())
}
