import AppKit

/// 主窗口里滚到哪一块：引导的“试一下”先记下，ContentView 取走；窗口还没开时，开了再取。
@MainActor
enum MainWindowPlace: String {
    case status, details, second, guarding
    private(set) static var pending: MainWindowPlace?
    static let requested = Notification.Name("WeChatUnrevokePlaceRequested")

    static func open(_ place: MainWindowPlace) {
        pending = place
        AppPresence.shared.openMain()
        NotificationCenter.default.post(name: requested, object: nil)
    }
    static func take() -> MainWindowPlace? { defer { pending = nil }; return pending }
}

/// 第一次打开的引导（共享 AppGuide）。会改微信的事只带到那个按钮前，由他自己点。
enum FirstRun {
    static var guide: AppGuideContent {
        func t(_ english: String, _ chinese: String) -> String { LifecycleText.pick(english, chinese) }
        func step(_ symbol: String, _ title: String, _ detail: String, _ place: MainWindowPlace, then: @escaping @MainActor () -> Void = {}) -> AppGuideContent.Step {
            .init(symbol: symbol, title: title, detail: detail, action: { MainActor.assumeIsolated { MainWindowPlace.open(place); then() } })
        }
        return AppGuideContent(
            title: t("WeChatUnrevoke in a minute", "一分钟会用 WeChatUnrevoke · 微信防撤回"),
            sentences: [
                t("Messages the other side recalls stay where you can read them.", "对方撤回的消息，你照样看得到。"),
                t("Only WeChat on this Mac is changed. Your chats are never read. Restore WeChat undoes it.", "只改这台 Mac 上的微信，不读你的聊天；点「还原微信」就改回原样。"),
                t("macOS may ask for a password, or to manage other apps. It works only if you allow it.", "系统可能要你输密码，或问能不能管理别的 App：允许了才改得动。"),
            ],
            steps: [
                step("shield.lefthalf.filled", t("Turn it on", "开启防撤回"), t("Press the blue button or Return. WeChat closes, is patched and opens again", "点蓝色按钮或按回车；微信会先退出，改好再打开"), .status),
                step("checkmark.shield", t("Is it working?", "看生效没有"), t("⌘R checks your WeChat again and lists every item", "⌘R 重新查一遍你的微信，一项一项列出来"), .details) { AppPresence.shared.recheck() },
                step("arrow.triangle.2.circlepath", t("After an update", "微信更新以后"), t("An update removes the patch. With this on, it is put back by itself", "更新会冲掉补丁；这里开着，就自己补回来"), .guarding),
                step("person.2", t("Two accounts", "登两个微信"), t("A second WeChat with its own login and chats", "做一份独立的微信，登录和聊天记录各归各"), .second),
            ],
            permissions: [
                .notifications(t("Tells you when a WeChat update removed the patch and you have to step in.", "微信更新冲掉补丁、要你动手时，马上告诉你。"), options: [.alert, .sound]),
            ],
            shortcuts: t("⌘R check again · ⌘, settings", "⌘R 重新检查 · ⌘, 设置"))
    }
}
