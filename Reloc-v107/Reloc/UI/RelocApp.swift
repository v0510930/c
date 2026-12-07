import AppIntents
import SwiftUI

@main
struct RelocApp: App {
    @ObservedObject private var viewModel = RelocViewModel.shared
    @StateObject private var activation = ActivationManager()

    init() {
        RelocAppShortcuts.updateAppShortcutParameters()
        RelocViewModel.applyLayoutDirection(isRTL: RelocViewModel.shared.appLanguage.isRTL)
    }

    var body: some Scene {
        let isRTL = viewModel.appLanguage.isRTL
        WindowGroup {
            if activation.isActivated {
                ContentView(viewModel: viewModel)
                    .id(isRTL)
                    .tint(RelocTheme.accent)
                    .preferredColorScheme(viewModel.appearanceMode.colorScheme)
                    .environment(\.locale, viewModel.appLanguage.locale)
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
                    .onAppear {
                        RelocViewModel.applyLayoutDirection(isRTL: isRTL)
                    }
                    .onOpenURL { url in
                        viewModel.handleIncomingURL(url)
                    }
            } else {
                ActivationGateView(manager: activation)
                    .environment(\.layoutDirection, isRTL ? .rightToLeft : .leftToRight)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: RelocViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $viewModel.selectedTab) {
            MapPickerView(viewModel: viewModel, switchToConfig: { viewModel.selectedTab = 1 })
                .tabItem {
                    Label(L10n.tr("tab.location"), systemImage: "location.north.circle.fill")
                }
                .tag(0)

            ConfigurationView(viewModel: viewModel)
                .tabItem {
                    Label(L10n.tr("tab.settings"), systemImage: "gearshape.fill")
                }
                .tag(1)

            ProtocolLogsView(viewModel: viewModel)
                .tabItem {
                    Label(L10n.tr("tab.logs"), systemImage: "waveform.path.ecg")
                }
                .tag(2)
        }
        .onAppear {
            viewModel.processPendingInboxFiles()
            // 后台自动恢复协调器：App 启动即挂载到单例 ViewModel，锁屏/后台也持续运行。
            // 只读公开状态、只调用公开 API，不改注入判定与会话生命周期。
            DistantSessionAutoRecovery.shared.attach(viewModel)
        }
        .relocOnChange(of: scenePhase) { phase in
            if phase == .active {
                viewModel.processPendingInboxFiles()
                // 远距离 / 长时间守护：用户显式开启「自动恢复中断会话」时，
                // 回到前台且存在中断记录、当前未在运行，则复用上游既有恢复入口续跑。
                // 默认关闭；不改任何会话/注入逻辑，仅调用公开 API。
                if UserDefaults.standard.bool(forKey: "reloc.autoResumeInterruptedSession"),
                   viewModel.interruptedSession != nil,
                   !viewModel.snapshot.isRunning {
                    viewModel.resumeInterruptedSession()
                }
            }
        }
        .alert(L10n.tr("common.alert.title"), isPresented: Binding(
            get: { viewModel.alertMessage != nil },
            set: { if !$0 { viewModel.alertMessage = nil } }
        )) {
            Button(L10n.tr("common.ok"), role: .cancel) {
                viewModel.alertMessage = nil
            }
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
    }
}
