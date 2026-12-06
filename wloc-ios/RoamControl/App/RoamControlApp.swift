import SwiftUI

@main
struct RoamControlApp: App {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var appModel = AppModel.shared
    // 设备授权状态：未激活时只显示门禁，不进入任何定位 / 配对界面。
    @State private var activation = ActivationManager()

    var body: some Scene {
        WindowGroup {
            Group {
                if activation.isActivated {
                    mainContent
                } else {
                    ActivationGateView(manager: activation)
                }
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        Group {
            if appModel.hasCompletedOnboarding || shouldBypassOnboarding {
                HomeView(
                    showDeviceSetupInitially: appModel.shouldPresentDeviceSetup
                        || shouldShowDeviceSetupInitially,
                    showSettingsInitially: shouldShowSettingsInitially
                )
                .transition(.opacity)
            } else {
                OnboardingView()
                    .transition(.opacity)
            }
        }
        .environment(appModel)
        .preferredColorScheme(preferredColorScheme)
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.25),
            value: appModel.hasCompletedOnboarding
        )
        .onOpenURL { url in
            appModel.handleOpenURL(url)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            appModel.appBecameActive()
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appModel.appearance {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }

    private var shouldBypassOnboarding: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--skip-onboarding")
            || shouldShowDeviceSetupInitially
            || shouldShowSettingsInitially
#else
        false
#endif
    }

    private var shouldShowDeviceSetupInitially: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--show-device-setup")
#else
        false
#endif
    }

    private var shouldShowSettingsInitially: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--show-settings")
#else
        false
#endif
    }
}
