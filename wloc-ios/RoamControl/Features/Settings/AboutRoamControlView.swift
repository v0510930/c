import SwiftUI

struct AboutRoamControlView: View {
    @Environment(AppModel.self) private var appModel
    @State private var expandedSections: Set<AboutSection> = [.acknowledgements, .disclaimer]

    var body: some View {
        List {
            appSummary

            CollapsibleSection("开源致谢", key: AboutSection.acknowledgements, expanded: $expandedSections) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本项目基于开源项目 Roam Control 修改而来。原代码遵循 MIT 许可，本项目以 AGPL-3.0 发布。感谢原作者的工作。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("Roam Control（上游项目）", destination: URL(string: "https://github.com/seanhowarthdev/Roam-Control")!)

                    Text("原生配对引擎使用 idevice，MIT 许可，版权归 Jackson Coxson 所有。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("idevice（原生引擎）", destination: URL(string: "https://github.com/jkcoxson/idevice")!)

                    Text("无需配对、无需 VPN 的虚拟外设定位注入：核心代码移植自 Reukix/Reloc（AGPL-3.0），NMEA 语句生成移植自 accessory-location（GPL-3.0），思路参考了 huami1314/Reloc。")
                        .fixedSize(horizontal: false, vertical: true)

                    Link("Reloc（虚拟外设方法，by huami）", destination: URL(string: "https://github.com/huami1314/Reloc")!)
                    Link("Reloc（原始仓库，Reukix）", destination: URL(string: "https://github.com/Reukix/Reloc")!)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }

            CollapsibleSection("免责声明", key: AboutSection.disclaimer, expanded: $expandedSections) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("wloc 仅供在你自己拥有并控制的设备上进行定位相关的开发与测试。")
                        .fixedSize(horizontal: false, vertical: true)

                    Text("位置模拟会影响所有依赖系统定位的应用。在使用导航、紧急呼叫、出行服务或位置共享功能之前，请务必先恢复真实位置。")
                        .fixedSize(horizontal: false, vertical: true)

                    Text("请勿用于误导他人、伪造证据、获取无权使用的服务、规避安全机制，或违反任何第三方服务的规则。使用本工具的一切后果由使用者自行承担。")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }

            CollapsibleSection("工作原理", key: AboutSection.quickStart, expanded: $expandedSections) {
                if appModel.virtualPathAvailable {
                    stepRow(1, "安装后打开即用，无需配对、无需 VPN。目前只支持固定位置，路线、跑步环线和摇杆需要配对。")
                    stepRow(2, "搜索、选择或放置一个位置。")
                    stepRow(3, "开始固定位置模拟，或预览移动路线。")
                } else {
                    stepRow(1, "配对这台 iPhone（仅需一次）。")
                    stepRow(2, tunnelStepText)
                    stepRow(3, "搜索、选择或放置一个位置。")
                    stepRow(4, "开始固定位置模拟，或预览移动路线。")
                }

                SettingsFootnote(workingPrincipleFooter)
            }

            CollapsibleSection("选择位置", key: AboutSection.selection, expanded: $expandedSections) {
                guideRow(
                    "搜索",
                    symbol: "magnifyingglass",
                    text: "按名称查找地点，或输入经纬度。选择结果后会清空搜索框，便于下次查找。"
                )
                guideRow(
                    "点按地图",
                    symbol: "hand.tap",
                    text: "可在地图任意位置放置精确图钉。点按卡片上的关闭按钮即可清除该图钉。"
                )
                guideRow(
                    "收藏",
                    symbol: "heart",
                    text: "保存所选地点以便日后快速使用。可在已保存地点界面中重命名或移除收藏。"
                )
                guideRow(
                    "收藏与历史",
                    symbol: "list.bullet.rectangle",
                    text: "在侧栏里打开已保存的收藏和最近使用的位置。左滑条目可将其移除。"
                )
                guideRow(
                    "恢复上次位置",
                    symbol: "arrow.clockwise",
                    text: "快速再次选择最近使用的位置。若不再需要该建议，可点按其关闭按钮。"
                )
            }

            CollapsibleSection("地图控件", key: AboutSection.map, expanded: $expandedSections) {
                guideRow(
                    "侧边栏",
                    symbol: "sidebar.right",
                    text: "贴在屏幕边缘的把手，往里拉或点一下展开，里面是收藏地球、移动方式、收藏与历史、设置。长按某个图标再上下滑，松手即选中。展开时点地图或拖地图，第一下只会把它收起。位置、大小、透明度可在「设置 → 外观 → 侧边栏」里调。"
                )
                guideRow(
                    "收藏地球",
                    symbol: "globe.asia.australia.fill",
                    text: "在侧栏里打开。收藏的地点立在地球上，点标签飞过去并选中，长按标签可改备注。路线进行中不能换地点。"
                )
                guideRow(
                    "天气",
                    symbol: "cloud.sun.fill",
                    text: "首页顶部右边的角标，显示你当前定位处的天气，长按查看详情。模拟时显示的是模拟位置的天气。可在「设置 → 天气」里关闭。"
                )
                guideRow(
                    "当前位置",
                    symbol: "location.fill",
                    text: "飞回这台 iPhone 的真实位置，并将地图回正北。"
                )
                guideRow(
                    "罗盘",
                    symbol: "safari",
                    text: "地图旋转时显示，用于指示地图朝向；点按可回正北。"
                )
                guideRow(
                    "连接状态",
                    symbol: "circle.fill",
                    text: "显示 wloc 处于就绪、连接中还是已激活状态。点按可查看连接详情。"
                )
                guideRow(
                    "设置",
                    symbol: "gearshape.fill",
                    text: "在侧栏里。更改外观与地图样式、检查连接、管理配对并查看应用信息。"
                )
            }

            CollapsibleSection("位置控制", key: AboutSection.control, expanded: $expandedSections) {
                guideRow(
                    "开始位置模拟",
                    symbol: "location.fill",
                    text: startSimulationText
                )
                guideRow(
                    "更新位置",
                    symbol: "arrow.triangle.2.circlepath",
                    text: "将进行中的位置会话移动到新选择的地点，无需重启整个连接流程。"
                )
                guideRow(
                    "停止位置模拟",
                    symbol: "location.slash.fill",
                    text: "结束当前会话并恢复这台 iPhone 的真实位置。"
                )
                if !appModel.virtualPathAvailable {
                    guideRow(
                        "飞行模式指引",
                        symbol: "airplane",
                        text: "使用移动数据时，请按提示临时打开飞行模式。本地连接可用后 wloc 会自动继续，并会告知你何时可以关闭飞行模式。"
                    )
                }
                guideRow(
                    "中断会话恢复",
                    symbol: "arrow.trianglehead.2.clockwise.rotate.90",
                    text: "如果 wloc 没有收到正常的结束信号，下次启动时可选择恢复会话、短暂重连以还原真实位置，或确认位置已恢复。"
                )
            }

            CollapsibleSection("移动路线", key: AboutSection.route, expanded: $expandedSections) {
                guideRow(
                    "预览移动路线",
                    symbol: "point.topleft.down.to.point.bottomright.curvepath",
                    text: "在开始前，先向 Apple 地图查询从当前位置到所选目的地的路线。"
                )
                guideRow(
                    "移动方式与速度",
                    symbol: "speedometer",
                    text: "在步行、跑步、骑行、驾车中选择一种，每种各有三档速度，也可以拖滑杆自定义。跑步与骑行沿用步行路网，只是速度不同。"
                )
                guideRow(
                    "跑步环线",
                    symbol: "figure.run",
                    text: "在侧栏的「移动方式」里选「跑步环线」，选个公里数，自动在起点周围规划一圈回到原地。起点用地图上选中的点，没选就用你现在的位置。可以调配速、点「换一条」，满意了点「开始跑步」。"
                )
                guideRow(
                    "开始移动",
                    symbol: "figure.walk.motion",
                    text: "开始让上报位置沿预览路线移动。你使用其他应用时移动仍会继续。"
                )
                guideRow(
                    "暂停或继续",
                    symbol: "pause.fill",
                    text: "在路线当前位置暂停，之后从暂停处继续。"
                )
                guideRow(
                    "沿路线返回",
                    symbol: "arrow.uturn.backward",
                    text: "到达后，沿原路线反向返回。"
                )
                guideRow(
                    "新位置",
                    symbol: "mappin.and.ellipse",
                    text: "保持当前会话并返回地图，以便选择其他目的地。"
                )
                guideRow(
                    "停止并恢复",
                    symbol: "stop.fill",
                    text: "停止移动、清除路线并恢复真实位置。二次确认可防止误操作。"
                )
            }

            CollapsibleSection("设置与支持", key: AboutSection.settings, expanded: $expandedSections) {
                guideRow(
                    "配对与连接",
                    symbol: "iphone.and.arrow.forward",
                    text: appModel.virtualPathAvailable ? "当前无需配对，安装后即可使用。" : "配对这台 iPhone（仅需一次），以便 wloc 能通过\(TunnelProvider.current.inlineName)识别它。"
                )
                guideRow(
                    "连接状态",
                    symbol: "stethoscope",
                    text: "检查当前连接状态，不改变位置。也可分享诊断报告。"
                )
                guideRow(
                    "重看介绍",
                    symbol: "sparkles",
                    text: "重新查看引导流程，不会删除你的配对、收藏、历史或偏好设置。"
                )
                guideRow(
                    "重置 wloc",
                    symbol: "arrow.counterclockwise",
                    text: "清除配对记录和已保存的应用选择，然后返回引导流程。"
                )
            }

            CollapsibleSection("项目信息", key: AboutSection.project, expanded: $expandedSections) {
                linkRow(
                    "Telegram 频道",
                    symbol: "paperplane.fill",
                    detail: "@wlocios",
                    url: "https://t.me/wlocios"
                )
                linkRow(
                    "项目地址",
                    symbol: "chevron.left.forwardslash.chevron.right",
                    detail: "GitHub",
                    url: "https://github.com/ios151/wloc-ios"
                )
            }
        }
        .navigationTitle("关于 wloc")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appSummary: some View {
        Section {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.blue, .cyan],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 74, height: 74)

                    Image(systemName: "location.north.circle.fill")
                        .font(.system(size: 38, weight: .semibold))
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                }

                VStack(spacing: 5) {
                    Text("wloc")
                        .font(.title2.bold())

                    Text("在一张简洁的地图上选择、测试并移动这台 iPhone 上报的位置。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .accessibilityElement(children: .combine)
        }
    }

    private var startSimulationText: String {
        let base = "开始将所选地点上报为这台 iPhone 的位置。"
        return appModel.virtualPathAvailable ? base : base + TunnelProvider.current.mustBeReadyHint
    }

    /// 未配置虚拟外设时，第二步取决于隧道由谁提供。
    private var tunnelStepText: String {
        switch TunnelProvider.current {
        case .builtIn: "启用本机隧道（wloc 自带，不必装别的应用）。"
        case .localDevVPN: "连接 LocalDevVPN。"
        case .proxyApp: "开启提供隧道的代理应用。"
        }
    }

    private var workingPrincipleFooter: String {
        let base = "wloc 仅用于在你自己的设备上进行基于位置的应用开发与测试。"
        if appModel.virtualPathAvailable {
            return base + "位置通过虚拟外设直接注入本机，不需要配对记录、VPN 或代理工具。"
        }
        switch TunnelProvider.current {
        case .builtIn:
            return base + "需要 wloc 自带的本机隧道提供回环连接。"
        case .localDevVPN:
            return base + "需要 LocalDevVPN 提供回环连接。"
        case .proxyApp:
            return base + "需要代理应用把 10.7.0.1 配成回环地址，由它提供隧道。"
        }
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.blue, in: Circle())

            Text(text)
                .font(.subheadline)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(number) 步。\(text)")
    }

    private func linkRow(_ title: String, symbol: String, detail: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.blue)
                    .frame(width: 26, height: 24)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 3)
        }
        .accessibilityLabel(title)
    }

    private func guideRow(_ title: String, symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 26, height: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))

                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(text)")
    }
}

private enum AboutSection: Hashable {
    case acknowledgements, disclaimer, quickStart, selection, map, control, route, settings, project
}

#Preview {
    NavigationStack {
        AboutRoamControlView()
            .environment(AppModel())
    }
}
