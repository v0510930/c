import SwiftUI

struct MobileDataGuidanceView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let guidance: MobileDataGuidance
    let onEnableTunnel: () -> Void
    let onRetry: () -> Void
    let onUseMobileData: () -> Void
    let onMobileDataOff: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void

    /// 隧道版自己提供隧道，标准版靠 LocalDevVPN，文案与按钮随之不同。
    private let provider = TunnelProvider.current

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView(.vertical, showsIndicators: false) {
                    content
                }
                .frame(maxHeight: 540)
            } else {
                content
            }
        }
        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 20 : 28)
        .padding(.top, 12)
        .padding(.bottom, 26)
        .frame(maxWidth: 520)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .shadow(color: .black.opacity(0.24), radius: 28, y: 12)
    }

    private var content: some View {
        VStack(spacing: 22) {
            Capsule()
                .fill(.secondary.opacity(0.45))
                .frame(width: 38, height: 5)

            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: iconColours,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(
                        width: dynamicTypeSize.isAccessibilitySize ? 68 : 82,
                        height: dynamicTypeSize.isAccessibilitySize ? 68 : 82
                    )

                Image(systemName: iconSymbol)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 10) {
                Text(title)
                    .font(.title2.bold())

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if guidance == .connectionHelp {
                Label(
                    provider.notFoundHint,
                    systemImage: "lock.shield"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                Button("重试", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)

                Button(provider.enableButtonTitle, action: onEnableTunnel)
                    .buttonStyle(.bordered)

                Button("我正在使用移动数据", action: onUseMobileData)
                    .buttonStyle(.bordered)

                Button("取消", role: .cancel, action: onCancel)
                    .foregroundStyle(.secondary)
            } else if guidance == .turnOff {
                HStack(spacing: 9) {
                    ProgressView()
                    Text("正在检测这台 iPhone…")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(.thinMaterial, in: Capsule())

                Label(
                    "wloc 应会自动继续。若未继续，请点按“继续”。",
                    systemImage: "checkmark.seal.fill"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                Button("继续", action: onMobileDataOff)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)

                Button(provider.enableButtonTitle, action: onEnableTunnel)
                    .buttonStyle(.bordered)

                Button("取消", role: .cancel, action: onCancel)
                    .foregroundStyle(.secondary)
            } else {
                Label("位置模拟中", systemImage: "location.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)

                Button("完成", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var title: String {
        switch guidance {
        case .connectionHelp:
            "仍在连接"
        case .turnOff:
            "打开飞行模式"
        case .turnBackOn:
            "关闭飞行模式"
        }
    }

    private var message: String {
        switch guidance {
        case .connectionHelp:
            "如果你使用 Wi‑Fi，请确认\(provider.inlineName)显示为\(provider.connectedStateName)后重试。仅在确实使用 4G 或 5G 时才选择移动数据。"
        case .turnOff:
            "请先确认\(provider.inlineName)显示为\(provider.connectedStateName)，再打开飞行模式，然后返回 wloc。若打开后连接随即中断，请改连 Wi‑Fi 重试。"
        case .turnBackOn:
            "安全位置会话已就绪。现在可以关闭飞行模式恢复网络；位置模拟会继续。"
        }
    }

    private var iconColours: [Color] {
        switch guidance {
        case .connectionHelp: [.purple, .indigo]
        case .turnOff: [.indigo, .blue]
        case .turnBackOn: [.green, .teal]
        }
    }

    private var iconSymbol: String {
        switch guidance {
        case .connectionHelp: "lock.shield.fill"
        case .turnOff: "airplane"
        case .turnBackOn: "checkmark"
        }
    }
}
