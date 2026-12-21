import Foundation
import CoreGraphics

@main
struct AuthPromptClassifierTests {

    private static func text(_ index: Int, _ s: String, role: String = "AXStaticText") -> AuthElementSnapshot {
        AuthElementSnapshot(index: index, role: role, subrole: "", enabled: true, texts: [s], buttonLabels: [])
    }

    private static func secure(_ index: Int, placeholder: String = "输入密码", enabled: Bool = true) -> AuthElementSnapshot {
        AuthElementSnapshot(index: index, role: "AXTextField", subrole: "AXSecureTextField",
                            enabled: enabled, texts: [placeholder], buttonLabels: [])
    }

    private static func field(_ index: Int, subrole: String = "", enabled: Bool = true) -> AuthElementSnapshot {
        AuthElementSnapshot(index: index, role: "AXTextField", subrole: subrole,
                            enabled: enabled, texts: [], buttonLabels: [])
    }

    private static func button(_ index: Int, _ label: String, enabled: Bool = true) -> AuthElementSnapshot {
        AuthElementSnapshot(index: index, role: "AXButton", subrole: "",
                            enabled: enabled, texts: [], buttonLabels: [label])
    }

    static func main() {
        // 1. 宿主路径白名单校验
        precondition(AuthHost(executablePath: "/System/Applications/Passwords.app/Contents/MacOS/Passwords") == .passwords)
        precondition(AuthHost(executablePath: "/System/Applications/Passwords.app/Contents/Library/LoginItems/PasswordsMenuBarExtra.app/Contents/MacOS/PasswordsMenuBarExtra") == .passwordsMenuBar)
        precondition(AuthHost(executablePath: "/System/Applications/System Settings.app/Contents/MacOS/System Settings") == .systemSettings)
        precondition(AuthHost(executablePath: "/System/Library/CoreServices/Applications/Keychain Access.app/Contents/MacOS/Keychain Access") == .keychainAccess)
        precondition(AuthHost(executablePath: "/System/Library/CoreServices/Installer.app/Contents/MacOS/Installer") == .installer)
        precondition(AuthHost(executablePath: "/System/Library/CoreServices/AuthorizationPromptService.app/Contents/MacOS/AuthorizationPromptService") == .authorizationPromptService)
        precondition(AuthHost(executablePath: "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/MacOS/SecurityAgent") == .authorizationAgent)
        precondition(AuthHost(executablePath: "/System/Library/Frameworks/Security.framework/Versions/A/MachServices/SecurityAgent.bundle/Contents/XPCServices/SecurityAgentHelper-arm64.xpc/Contents/MacOS/SecurityAgentHelper-arm64") == .authorizationAgent)
        precondition(AuthHost(executablePath: "/System/Library/Frameworks/LocalAuthentication.framework/Support/coreautha.bundle/Contents/MacOS/coreautha") == .localAuthentication)
        precondition(AuthHost(executablePath: "/System/Library/Frameworks/LocalAuthentication.framework/Support/userauthd") == .localAuthentication)
        precondition(AuthHost(executablePath: "/System/Library/PrivateFrameworks/LocalAuthenticationUI.framework/Versions/A/XPCServices/LocalAuthenticationRemoteService.xpc/Contents/MacOS/LocalAuthenticationRemoteService") == .localAuthentication)
        // 浏览器 / App Store / 第三方 App 绝不纳入宿主白名单
        precondition(AuthHost(executablePath: "/Applications/Safari.app/Contents/MacOS/Safari") == nil)
        precondition(AuthHost(executablePath: "/System/Applications/App Store.app/Contents/MacOS/App Store") == nil)
        precondition(AuthHost(executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome") == nil)

        // 2. Apple「密码」App 锁定页（带工具栏 AXSearchField + 无按钮回车提交）必须命中！
        let passwordsCtx = AuthScopeContext(
            host: .passwords, isWindowRoot: true, isSheetOrPopover: false,
            isDialogOrModal: false, bounds: CGRect(x: 0, y: 0, width: 920, height: 640)
        )
        let passwordsLockedWithSearch = [
            field(0, subrole: "AXSearchField", enabled: true),
            text(1, "“密码”已锁定"),
            text(2, "输入用户“guhee”的密码解锁。"),
            secure(3, placeholder: "输入密码"),
        ]
        precondition(AuthPromptClassifier.classify(context: passwordsCtx, elements: passwordsLockedWithSearch)
            == .password(fieldIndex: 3, submitIndex: nil))

        // 3. Apple「密码」App 使用 LocalAuthenticationUI 文案（“此内容已被锁定”）+ 触控 ID 按钮
        let passwordsTouchID = [
            field(0, subrole: "AXSearchField", enabled: false),
            text(1, "此内容已被锁定"),
            button(2, "使用密码…"),
        ]
        precondition(AuthPromptClassifier.classify(context: passwordsCtx, elements: passwordsTouchID)
            == .usePassword(buttonIndex: 2))

        // 4. Apple「密码」App 编辑页面（含用户名普通输入框 + 密码安全框，无锁定标题）绝不能误填！
        let passwordsEditPage = [
            field(0, subrole: "", enabled: true), // 用户名
            secure(1, placeholder: "网站密码"),
            button(2, "保存"),
        ]
        precondition(AuthPromptClassifier.classify(context: passwordsCtx, elements: passwordsEditPage) == nil)

        // 5. 菜单栏「密码」弹窗（PasswordsMenuBarExtra）
        let menuBarCtx = AuthScopeContext(
            host: .passwordsMenuBar, isWindowRoot: true, isSheetOrPopover: true,
            isDialogOrModal: false, bounds: CGRect(x: 0, y: 0, width: 320, height: 420)
        )
        let menuBarLocked = [
            text(0, "使用触控ID或输入密码以继续。"),
            secure(1, placeholder: "输入密码"),
        ]
        precondition(AuthPromptClassifier.classify(context: menuBarCtx, elements: menuBarLocked)
            == .password(fieldIndex: 1, submitIndex: nil))

        // 6. SecurityAgent 管理员安装/修改设置弹窗（含「重设密码」链接和「安装帮助程序」提交按钮）
        let secCtx = AuthScopeContext(
            host: .authorizationAgent, isWindowRoot: true, isSheetOrPopover: false,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 320, height: 340)
        )
        let secInstall = [
            text(0, "安装器想要安装新的帮助程序。"),
            field(1, subrole: "", enabled: true),
            secure(2),
            button(3, "取消"),
            button(4, "安装帮助程序"),
        ]
        precondition(AuthPromptClassifier.classify(context: secCtx, elements: secInstall)
            == .password(fieldIndex: 2, submitIndex: 4))

        // 7. SecurityAgent 钥匙串确认：优先按「允许」，不自动按「始终允许」；允许含「加密」字样的钥匙串提示
        let secKeychain = [
            text(0, "Codesign想要使用你钥匙串中的密钥进行加密。"),
            secure(1),
            button(2, "拒绝"),
            button(3, "始终允许"),
            button(4, "允许"),
        ]
        precondition(AuthPromptClassifier.classify(context: secCtx, elements: secKeychain)
            == .password(fieldIndex: 1, submitIndex: 4))

        // 8. 修改密码 / 新建密码弹窗（多个安全框或「新密码」标题）必须拒绝
        let changePw = [
            text(0, "请为钥匙串“登录”输入新密码。"),
            secure(1),
            secure(2),
            button(3, "好"),
        ]
        precondition(AuthPromptClassifier.classify(context: secCtx, elements: changePw) == nil)

        // 9. 系统设置内嵌 LAAuthenticationView（全尺寸窗口但含锁定文案）与认证 Sheet
        let settingsMainCtx = AuthScopeContext(
            host: .systemSettings, isWindowRoot: true, isSheetOrPopover: false,
            isDialogOrModal: false, bounds: CGRect(x: 0, y: 0, width: 780, height: 740)
        )
        let settingsEmbedded = [
            text(0, "此内容已被锁定"),
            text(1, "输入密码以解锁。"),
            secure(2),
            button(3, "解锁"),
        ]
        precondition(AuthPromptClassifier.classify(context: settingsMainCtx, elements: settingsEmbedded)
            == .password(fieldIndex: 2, submitIndex: 3))

        let settingsSheetCtx = AuthScopeContext(
            host: .systemSettings, isWindowRoot: false, isSheetOrPopover: true,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 420, height: 260)
        )
        let settingsSheet = [
            text(0, "使用触控ID或输入密码允许此操作。"),
            button(1, "取消"),
            button(2, "使用密码…"),
        ]
        precondition(AuthPromptClassifier.classify(context: settingsSheetCtx, elements: settingsSheet)
            == .usePassword(buttonIndex: 2))

        // 10. 钥匙串访问 & 安装器 Sheet
        let kcSheetCtx = AuthScopeContext(
            host: .keychainAccess, isWindowRoot: false, isSheetOrPopover: true,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 400, height: 220)
        )
        let kcUnlock = [
            text(0, "请输入钥匙串密码。"),
            secure(1),
            button(2, "取消"),
            button(3, "好"),
        ]
        precondition(AuthPromptClassifier.classify(context: kcSheetCtx, elements: kcUnlock)
            == .password(fieldIndex: 1, submitIndex: 3))

        let installerSheetCtx = AuthScopeContext(
            host: .installer, isWindowRoot: false, isSheetOrPopover: true,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 420, height: 260)
        )
        let installerAuth = [
            text(0, "安装器想要安装新软件。"),
            secure(1),
            button(2, "安装软件"),
        ]
        precondition(AuthPromptClassifier.classify(context: installerSheetCtx, elements: installerAuth)
            == .password(fieldIndex: 1, submitIndex: 2))

        // 11. CoreServicesUIAgent：拒绝加密磁盘映像密码弹窗，接受明确管理员密码弹窗
        let sysDialogCtx = AuthScopeContext(
            host: .systemDialog, isWindowRoot: true, isSheetOrPopover: false,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 400, height: 220)
        )
        let dmgPrompt = [
            text(0, "输入密码以打开加密磁盘映像“backup.dmg”。"),
            secure(1),
            button(2, "好"),
        ]
        precondition(AuthPromptClassifier.classify(context: sysDialogCtx, elements: dmgPrompt) == nil)

        let adminPrompt = [
            text(0, "输入管理员密码允许此操作。"),
            secure(1),
            button(2, "允许"),
        ]
        precondition(AuthPromptClassifier.classify(context: sysDialogCtx, elements: adminPrompt)
            == .password(fieldIndex: 1, submitIndex: 2))

        // 12. 严禁接管 NearbyPass 自己访问钥匙串的弹窗（否则去读钥匙串会导致主线程死锁）
        let ownKeychainCtx = AuthScopeContext(
            host: .authorizationAgent, isWindowRoot: true, isSheetOrPopover: false,
            isDialogOrModal: true, bounds: CGRect(x: 0, y: 0, width: 420, height: 220)
        )
        let ownKeychainPromptZH = [
            text(0, "NearbyPass 想要访问你的钥匙串中的密钥 “NearbyPass 登录密码”。"),
            text(1, "若要给予许可，请输入“登录”钥匙串的密码。"),
            secure(2),
            button(3, "始终允许"),
            button(4, "拒绝"),
            button(5, "允许"),
        ]
        precondition(AuthPromptClassifier.classify(context: ownKeychainCtx, elements: ownKeychainPromptZH) == nil)

        let ownKeychainPromptEN = [
            text(0, "NearbyPass wants to access key \"NearbyPass\" in your keychain."),
            secure(1),
            button(2, "Allow"),
        ]
        precondition(AuthPromptClassifier.classify(context: ownKeychainCtx, elements: ownKeychainPromptEN) == nil)

        // 其他软件访问钥匙串仍正常放行
        let otherKeychainPrompt = [
            text(0, "Chrome 想要访问你的钥匙串中的密钥 “Chrome Safe Storage”。"),
            secure(1),
            button(2, "允许"),
        ]
        precondition(AuthPromptClassifier.classify(context: ownKeychainCtx, elements: otherKeychainPrompt)
            == .password(fieldIndex: 1, submitIndex: 2))

        print("认证弹窗与苹果密码 App 分类测试全部通过")
    }
}
