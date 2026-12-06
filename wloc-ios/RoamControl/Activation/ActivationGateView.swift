import SwiftUI
import UIKit

/// 启动时的设备授权门禁。展示设备码、接收注册机签发的激活码。
/// 只负责授权校验，不参与任何定位 / 配对 / 隧道逻辑。
struct ActivationGateView: View {
    @ObservedObject var manager: ActivationManager
    @State private var code = ""
    @State private var errorMessage = ""
    @State private var copied = false

    private let deviceCode: String

    init(manager: ActivationManager) {
        self.manager = manager
        self.deviceCode = manager.deviceCode
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.96, green: 0.97, blue: 1.0),
                    Color(red: 0.89, green: 0.93, blue: 1.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 46, weight: .semibold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.blue, .purple],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    Text("怪咖定位 · 设备授权")
                        .font(.title2.bold())

                    Text("把下方设备码发给管理员，用注册机生成激活码后粘贴到下面。一个激活码只对本机有效，可设置有效期。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    deviceCodeCard

                    if !manager.isActivated, let expired = manager.expiryDate {
                        HStack(spacing: 8) {
                            Image(systemName: "clock.badge.exclamationmark")
                            Text("授权已于 \(Self.format(expired)) 到期，请联系管理员续期")
                                .font(.footnote)
                        }
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("激活码").font(.caption).foregroundStyle(.secondary)
                        TextEditor(text: $code)
                            .font(.system(.footnote, design: .monospaced))
                            .frame(height: 70)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Button {
                        verify()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill")
                            Text("激活").fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(.white)
                        .background(
                            LinearGradient(
                                colors: [.blue, .purple],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    Text("激活状态保存在本机，不影响定位功能。永久码可直接用；限时码格式为 RLC2-到期日-签名。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(22)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
            }
        }
    }

    private var deviceCodeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本机设备码")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = deviceCode
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? "已复制" : "复制",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption.weight(.semibold))
                }
            }

            Text(deviceCode)
                .font(.system(.subheadline, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(10)
        }
    }

    private func verify() {
        if manager.activate(with: code) {
            errorMessage = ""
        } else {
            errorMessage = "激活码无效、已过期，或不是为本机设备码生成。"
        }
    }

    private static func format(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
