// AuthPromptClassifier.swift — 系统认证弹窗与「密码」App 锁定页的纯分类器（独立可单测）
//
// 安全底线：
//   · 只匹配经过白名单校验的 macOS 系统认证宿主与系统内置应用，绝不触碰浏览器网页、第三方登录窗或 Apple ID 弹窗。
//   · 拒绝任何「新建 / 修改密码」（多安全框、新密码提示）或「加密磁盘映像 / 压缩包密码」弹窗。
//   · 对「密码」App 严格区分「锁定解锁页」与「条目编辑页」，避免把 Mac 登录密码误填进网站密码字段。
import Foundation
import CoreGraphics

enum AuthHost: Equatable {
    case authorizationAgent
    case localAuthentication
    case authorizationPromptService
    case passwords
    case passwordsMenuBar
    case systemSettings
    case keychainAccess
    case installer
    case systemDialog

    init?(executablePath path: String) {
        switch path {
        case "/System/Applications/Passwords.app/Contents/MacOS/Passwords":
            self = .passwords
        case "/System/Applications/Passwords.app/Contents/Library/LoginItems/PasswordsMenuBarExtra.app/Contents/MacOS/PasswordsMenuBarExtra":
            self = .passwordsMenuBar
        case "/System/Applications/System Settings.app/Contents/MacOS/System Settings":
            self = .systemSettings
        case "/System/Library/CoreServices/Applications/Keychain Access.app/Contents/MacOS/Keychain Access":
            self = .keychainAccess
        case "/System/Library/CoreServices/Installer.app/Contents/MacOS/Installer":
            self = .installer
        case "/System/Library/CoreServices/AuthorizationPromptService.app/Contents/MacOS/AuthorizationPromptService":
            self = .authorizationPromptService
        case "/System/Library/CoreServices/CoreServicesUIAgent.app/Contents/MacOS/CoreServicesUIAgent",
             "/System/Library/CoreServices/UserNotificationCenter.app/Contents/MacOS/UserNotificationCenter":
            self = .systemDialog
        default:
            guard path.hasPrefix("/System/Library/") else { return nil }
            if path.hasSuffix("/SecurityAgent.bundle/Contents/MacOS/SecurityAgent")
                || path.hasSuffix("/SecurityAgent.app/Contents/MacOS/SecurityAgent")
                || path.hasSuffix("/SecurityAgentHelper-arm64.xpc/Contents/MacOS/SecurityAgentHelper-arm64")
                || path.hasSuffix("/SecurityAgentHelper-x86_64.xpc/Contents/MacOS/SecurityAgentHelper-x86_64") {
                self = .authorizationAgent
            } else if path.hasSuffix("/coreautha.bundle/Contents/MacOS/coreautha")
                || path.hasSuffix("/LocalAuthenticationRemoteService.xpc/Contents/MacOS/LocalAuthenticationRemoteService")
                || path.hasSuffix("/LocalAuthentication.framework/Support/coreauthd")
                || path.hasSuffix("/LocalAuthentication.framework/Support/userauthd") {
                self = .localAuthentication
            } else {
                return nil
            }
        }
    }

    var isPasswordsApp: Bool {
        self == .passwords || self == .passwordsMenuBar
    }

    /// 是否允许较小的窗口/嵌入视图尺寸（如菜单栏弹窗、LocalAuthentication 嵌入视图）
    var allowsCompactSurface: Bool {
        switch self {
        case .localAuthentication, .passwordsMenuBar, .authorizationPromptService:
            return true
        default:
            return false
        }
    }

    /// 需要在确认浮窗里展示的来源文案
    var confirmReason: String {
        switch self {
        case .passwords:
            return "为「密码」App 的解锁界面填入登录密码"
        case .passwordsMenuBar:
            return "为菜单栏「密码」弹窗填入登录密码"
        case .systemSettings:
            return "为「系统设置」的认证弹窗填入登录密码"
        case .keychainAccess:
            return "为「钥匙串访问」解锁填入登录密码"
        case .installer:
            return "为「安装器」管理员授权填入登录密码"
        case .localAuthentication:
            return "为系统身份认证（触控 ID / 密码）填入登录密码"
        case .authorizationAgent, .authorizationPromptService, .systemDialog:
            return "为这次系统授权自动填入登录密码"
        }
    }
}

struct AuthElementSnapshot: Equatable {
    let index: Int
    let role: String
    let subrole: String
    let enabled: Bool
    let texts: [String]          // title / description / value / placeholder
    let buttonLabels: [String]   // title / description（仅用于按钮匹配）
}

struct AuthScopeContext: Equatable {
    let host: AuthHost
    let isWindowRoot: Bool
    let isSheetOrPopover: Bool
    let isDialogOrModal: Bool
    let bounds: CGRect
}

enum AuthPromptMatch: Equatable {
    case password(fieldIndex: Int, submitIndex: Int?)
    case usePassword(buttonIndex: Int)
}

enum AuthPromptClassifier {

    static let passwordActions: Set<String> = [
        "use password", "use password instead", "enter password", "unlock with password",
        "authenticate using your password",
        "使用密码", "输入密码", "使用密码解锁", "使用密码进行认证",
        "使用密碼", "輸入密碼", "使用密碼解鎖", "使用密碼進行認證",
    ]

    static let unlockActions: Set<String> = [
        "unlock", "unlock passwords",
        "解锁", "解锁密码", "解鎖", "解鎖密碼",
    ]

    /// 安全的单次授权提交按钮（明确排除「始终允许 / Always Allow」以免越权持久放行）
    static let submitActions: Set<String> = unlockActions.union([
        "ok", "modify settings", "update settings", "modify configuration",
        "install software", "install helper", "install",
        "continue", "allow", "allow access", "authenticate", "confirm",
        "好", "修改设置", "修改設定", "更新设置", "更新設定", "修改配置",
        "安装软件", "安裝軟體", "安装帮助程序", "安裝輔助程式", "安装", "安裝",
        "确定", "確定", "确认", "確認",
        "继续", "繼續", "允许", "允許", "允许访问", "允許取用",
        "认证", "認證", "验证", "驗證",
    ])

    /// 「密码」App / LocalAuthenticationUI 锁定界面的提示文案（来自 macOS PasswordManagerUI / LocalAuthenticationUI）
    private static let passwordsLockCues = [
        "passwordsislocked", "passwordsarelocked", "thiscontentislocked",
        "touchidtounlockpasswords", "enteryourpasswordtounlock",
        "touchidorenteryourpassword", "authenticatewithapplewatchorenteryourpassword",
        "approvewithapplewatchorenteryourpassword", "enterthepasswordfortheuser",
        "密码已锁定", "密碼已鎖定", "密碼已鎖住", "此内容已被锁定", "此內容已鎖定",
        "使用触控id解锁密码", "使用touchid來解鎖密碼", "使用touchid解锁密码",
        "输入密码以解锁", "輸入密碼來解鎖",
        "使用触控id或输入密码", "使用touchid或輸入密碼",
        "通过applewatch认证或输入密码", "使用applewatch批准或输入密码",
        "使用applewatch認證或輸入密碼", "使用applewatch進行核准或輸入密碼",
        "输入用户", "輸入使用者",
    ]

    /// 通用系统设置内嵌解锁提示（例如 System Settings 中嵌入的 LAAuthenticationView）
    private static let embeddedUnlockCues = [
        "thiscontentislocked", "enteryourpasswordtounlock",
        "touchidorenteryourpasswordtounlock", "approvewithapplewatchorenteryourpasswordtounlock",
        "此内容已被锁定", "此內容已鎖定", "输入密码以解锁", "輸入密碼來解鎖",
        "使用触控id或输入密码以解锁", "使用touchid或輸入密碼來解鎖",
    ]

    /// 明确的「设置新密码 / 修改密码」提示，绝不自动填写登录密码
    private static let passwordCreationCues = [
        "enteranewpassword", "newpassword", "verifypassword", "createapassword",
        "reenterpassword", "confirmpassword",
        "输入新密码", "輸入新密碼", "新密码", "新密碼",
        "验证密码", "驗證密碼", "确认密码", "確認密碼", "创建密码", "建立密碼",
    ]

    /// 通用系统弹窗（CoreServicesUIAgent / UserNotificationCenter）的明确登录/管理员密码信号
    private static let systemLoginCues = [
        "administrator", "loginpassword", "userpassword",
        "enteryourpasswordtoallow", "enteryourpasswordtocontinue",
        "管理员", "管理者", "登录密码", "登入密碼", "用户密码", "使用者密碼",
        "输入密码允许此操作", "输入你的密码以继续", "輸入密碼來允許此操作", "輸入密碼來繼續",
    ]

    /// 明确不属于 Mac 登录密码的提示（磁盘映像、加密归档、Apple 账户、恢复密钥等）
    private static let nonLoginPasswordCues = [
        "diskimage", "encrypteddisk", "encryptedvolume", "encryptedarchive",
        "appleid", "appleaccount", "icloudpassword", "recoverykey",
        "磁盘映像", "磁碟映像", "加密磁盘", "加密宗卷", "加密卷", "加密压缩", "加密归档", "加密封存",
        "apple账户", "apple帳號", "icloud密码", "icloud密碼", "恢复密钥", "復原密鑰",
    ]

    /// NearbyPass 自己访问登录钥匙串的授权弹窗：绝对不能尝试自动填写！
    /// 否则去读钥匙串会同步等待该弹窗本身，直接造成主线程死锁。
    private static let ownKeychainItemCues = [
        "nearbypass登录密码", "nearbypass登入密碼", "nearbypass自动授权密码", "nearbypass自動授權密碼",
    ]
    private static let keychainWordCues = [
        "keychain", "钥匙串", "鑰匙圈", "密钥", "密鑰",
    ]

    private static let punctuation = CharacterSet(charactersIn: ".…⋯ \n\t:：")
    private static let headingSeparators = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "\"“”‘’「」『』,，。!！?？·•\u{00A0}")
    )

    static func normalizeButtonLabel(_ raw: String) -> String {
        raw.lowercased().trimmingCharacters(in: punctuation)
    }

    static func normalizeText(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: headingSeparators)
            .joined()
    }

    static func classify(context: AuthScopeContext, elements: [AuthElementSnapshot]) -> AuthPromptMatch? {
        let secureFields = elements.filter { $0.subrole == "AXSecureTextField" && $0.enabled }
        let buttons = elements.filter { $0.role == "AXButton" && $0.enabled }

        let allStaticNormalized = elements
            .filter { $0.role == "AXStaticText" || $0.role == "AXHeading" }
            .flatMap(\.texts)
            .map(normalizeText)
            .filter { !$0.isEmpty }

        // 任何宿主只要出现多个安全输入框，或明确是「创建/修改新密码」，或为 NearbyPass 自己的钥匙串弹窗，一律拒绝
        if secureFields.count > 1 { return nil }
        if containsAny(in: allStaticNormalized, cues: passwordCreationCues) { return nil }
        if isOwnKeychainPrompt(normalizedTexts: allStaticNormalized) { return nil }

        let fallback = buttons.first { button in
            button.buttonLabels.contains { passwordActions.contains(normalizeButtonLabel($0)) }
        }
        let unlock = buttons.first { button in
            button.buttonLabels.contains { unlockActions.contains(normalizeButtonLabel($0)) }
        }
        let submit = buttons.first { button in
            button.buttonLabels.contains { submitActions.contains(normalizeButtonLabel($0)) }
        }

        switch context.host {
        case .passwords, .passwordsMenuBar:
            if secureFields.isEmpty {
                return fallback.map { .usePassword(buttonIndex: $0.index) }
            }
            guard let field = secureFields.first else { return nil }

            // 密码 App 编辑页面有网站/用户名等普通启用输入框；
            // 注意忽略工具栏搜索框（AXSearchField）以及未启用的输入框，否则会误杀真正的锁定页。
            let competingEditFields = elements.contains { el in
                el.index != field.index
                    && el.role == "AXTextField"
                    && el.subrole != "AXSearchField"
                    && el.enabled
            }
            guard !competingEditFields else { return nil }

            let hasLockCue = hasPasswordsLockCue(staticTexts: allStaticNormalized, fieldTexts: field.texts)
            guard unlock != nil || hasLockCue || context.host == .passwordsMenuBar else {
                return nil
            }
            return .password(fieldIndex: field.index, submitIndex: unlock?.index)

        case .systemSettings:
            if context.isWindowRoot && !context.isSheetOrPopover {
                let isCompact = context.bounds.width <= 560 && context.bounds.height <= 680
                let hasEmbeddedUnlock = containsAny(in: allStaticNormalized, cues: embeddedUnlockCues)
                guard context.isDialogOrModal || isCompact || hasEmbeddedUnlock else {
                    return nil
                }
            }
            if secureFields.isEmpty {
                return fallback.map { .usePassword(buttonIndex: $0.index) }
            }
            guard let field = secureFields.first else { return nil }
            return .password(fieldIndex: field.index, submitIndex: submit?.index)

        case .keychainAccess, .installer:
            // 只处理附着弹窗 / Sheet / 对话框，不触碰主窗口
            guard context.isSheetOrPopover || context.isDialogOrModal
                || (context.bounds.width <= 560 && context.bounds.height <= 500) else {
                return nil
            }
            if secureFields.isEmpty {
                return fallback.map { .usePassword(buttonIndex: $0.index) }
            }
            guard let field = secureFields.first else { return nil }
            return .password(fieldIndex: field.index, submitIndex: submit?.index)

        case .systemDialog:
            // 通用系统弹窗必须明确是管理员/登录密码，且绝不能是加密 DMG / 压缩包 / Apple 账户密码
            guard !containsAny(in: allStaticNormalized, cues: nonLoginPasswordCues),
                  containsAny(in: allStaticNormalized, cues: systemLoginCues) else {
                return nil
            }
            if secureFields.isEmpty {
                return fallback.map { .usePassword(buttonIndex: $0.index) }
            }
            guard let field = secureFields.first else { return nil }
            return .password(fieldIndex: field.index, submitIndex: submit?.index)

        case .authorizationAgent, .localAuthentication, .authorizationPromptService:
            if containsAny(in: allStaticNormalized, cues: nonLoginPasswordCues) {
                return nil
            }
            if secureFields.isEmpty {
                return fallback.map { .usePassword(buttonIndex: $0.index) }
            }
            guard let field = secureFields.first else { return nil }
            return .password(fieldIndex: field.index, submitIndex: submit?.index)
        }
    }

    private static func hasPasswordsLockCue(staticTexts: [String], fieldTexts: [String]) -> Bool {
        if containsAny(in: staticTexts, cues: passwordsLockCues) {
            return true
        }
        // 部分版本锁定页只显示安全输入框的 placeholder（如「输入密码」/「Enter password」）
        let normalizedField = fieldTexts.map(normalizeText)
        return normalizedField.contains {
            $0 == "输入密码" || $0 == "輸入密碼" || $0 == "enterpassword"
                || $0.contains("密码解锁") || $0.contains("密碼解鎖") || $0.contains("passwordtounlock")
        }
    }

    private static func isOwnKeychainPrompt(normalizedTexts: [String]) -> Bool {
        if containsAny(in: normalizedTexts, cues: ownKeychainItemCues) {
            return true
        }
        let joined = normalizedTexts.joined()
        return joined.contains("nearbypass") && keychainWordCues.contains { joined.contains($0) }
    }

    private static func containsAny(in normalizedTexts: [String], cues: [String]) -> Bool {
        for text in normalizedTexts {
            for cue in cues where text.contains(cue) {
                return true
            }
        }
        return false
    }
}
