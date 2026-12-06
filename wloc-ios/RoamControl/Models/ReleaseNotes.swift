import Foundation

/// 一次版本更新的说明。
struct ReleaseNote {
    struct Highlight: Identifiable {
        let symbol: String
        let title: String
        let detail: String

        var id: String { title }
    }

    let version: String
    let build: String
    let summary: String
    let highlights: [Highlight]

    /// 用于判断用户是否已经看过该版本的说明。
    var identifier: String {
        version + "(" + build + ")"
    }
}

/// 版本更新说明。
///
/// 每次发版时替换 `current`，并同步递增工程里的版本号与构建号——
/// 标识符由两者拼成，版本号不变则升级后不会再次弹出。
/// 用户升级后首次打开应用会自动看到一次，之后不再打扰。
enum ReleaseNotes {
    static let current = ReleaseNote(
        version: "1.3",
        build: "38",
        summary: "这版新增不配对方案和无码配对，支持 iPad，首页也按苹果地图的样子重排了。",
        highlights: [
            ReleaseNote.Highlight(
                symbol: "location.fill",
                title: "不配对也能用",
                detail: "首页选点、开始模拟即可，不用配对，也不用开 VPN。目前只支持固定位置，路线、跑步环线和摇杆仍需要配对。"
            ),
            ReleaseNote.Highlight(
                symbol: "iphone.and.arrow.forward",
                title: "无码配对",
                detail: "iOS 27 及以上可用。点「与 wloc 配对」后按系统提示确认，不用输入六位码。原来的配对码方式照常保留。"
            ),
            ReleaseNote.Highlight(
                symbol: "mappin.circle.fill",
                title: "支持 iPad",
                detail: "iPad 也能安装使用。首页的卡片和按钮在大屏上限宽，不会铺满整个屏幕。"
            ),
            ReleaseNote.Highlight(
                symbol: "location.fill",
                title: "首页改成苹果地图式",
                detail: "搜索栏放在底部，选中地点时才弹出卡片，天气在左上角。"
            ),
            ReleaseNote.Highlight(
                symbol: "hand.tap",
                title: "红字提示可以关",
                detail: "「仍在查找你的真实位置」右侧有 ×，6 秒后也会自动收起。停止模拟后不再弹出。"
            ),
            ReleaseNote.Highlight(
                symbol: "checkmark.shield.fill",
                title: "底层连接库升级",
                detail: "设备连接用的库升到 0.1.68，配对和隧道相关的上游修复一并带入。界面和用法没有变化。"
            ),
        ]
    )
}
