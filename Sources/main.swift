import AppKit

func installAppBundle(from src: URL, to dst: URL) throws {
    let fm = FileManager.default
    let parent = dst.deletingLastPathComponent()
    let token = UUID().uuidString
    let staged = parent.appendingPathComponent(".\(dst.lastPathComponent).installing-\(token)")
    let backup = parent.appendingPathComponent(".\(dst.lastPathComponent).backup-\(token)")
    var hasBackup = false

    do {
        try fm.copyItem(at: src, to: staged)
        if fm.fileExists(atPath: dst.path) {
            try fm.moveItem(at: dst, to: backup)
            hasBackup = true
        }
        do {
            try fm.moveItem(at: staged, to: dst)
        } catch {
            if hasBackup { try? fm.moveItem(at: backup, to: dst) }
            throw error
        }
        if hasBackup { try? fm.removeItem(at: backup) }
    } catch {
        try? fm.removeItem(at: staged)
        throw error
    }
}

// 自更新安装：把自己复制到 /Applications（App 自身不受 DSH 沙盒限制）
if CommandLine.arguments.contains("--install-to-applications") {
    let src = Bundle.main.bundleURL
    let dst = URL(fileURLWithPath: "/Applications/NearbyPass.app")
    do {
        try installAppBundle(from: src, to: dst)
        print("已安装到 \(dst.path)")
        exit(0)
    } catch {
        print("安装失败: \(error)")
        exit(1)
    }
}

// main.swift — 入口

// 诊断报告：输出到标准输出，方便终端里直接提 issue（GUI 里对应「导出诊断日志」）
if CommandLine.arguments.contains("--dump-diagnostics") {
    _ = PresenceMonitor.shared              // 建起蓝牙监听，状态才会上报
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    print(Diagnostics.buildReport())
    exit(0)
}

if CommandLine.arguments.contains("--dump-auth") {
    print(AuthDialogHandler.debugDumpVisibleAuthHosts())
    exit(0)
}

// 登录项：查看 / 设置（排查"重启后没反应"时用）
if CommandLine.arguments.contains("--login-item-status") {
    print("登录项状态: \(LoginItem.statusText)  enabled=\(LoginItem.isEnabled)  requiresApproval=\(LoginItem.needsApproval)")
    exit(0)
}
if CommandLine.arguments.contains("--login-item-enable") {
    if let err = LoginItem.set(true) { print("注册失败: \(err)"); exit(1) }
    print("注册结果: \(LoginItem.statusText)")
    exit(0)
}
if CommandLine.arguments.contains("--login-item-disable") {
    if let err = LoginItem.set(false) { print("取消失败: \(err)"); exit(1) }
    print("取消结果: \(LoginItem.statusText)")
    exit(0)
}

// 调试：只查一次更新然后退出（不受单实例锁影响）
if CommandLine.arguments.contains("--check-update") {
    Task {
        let sim = CommandLine.arguments.dropFirst().first { !$0.hasPrefix("--") }
        await Updater.shared.debugCheck(simulateVersion: sim)
        exit(0)
    }
    RunLoop.main.run()
}

if CommandLine.arguments.contains("--force-install") {
    Updater.shared.debugForceInstall()
    RunLoop.main.run()
}

if CommandLine.arguments.contains("--print-install-script") {
    Updater.shared.debugInstallScript()
    exit(0)
}

if CommandLine.arguments.contains("--download-and-verify") {
    Task {
        await Updater.shared.debugDownloadAndVerify()
        exit(0)
    }
    RunLoop.main.run()
}

// MARK: - 单实例锁
let supportDir = URL(fileURLWithPath: NSHomeDirectory())
    .appendingPathComponent("Library/Application Support/NearbyPass", isDirectory: true)
try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

let lockURL = supportDir.appendingPathComponent("nearbypass.lock")
let lockFD = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
if lockFD >= 0 {
    if flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
        DistributedNotificationCenter.default().post(
            name: NSNotification.Name("com.lcg.nearbypass.showSettings"), object: nil)
        usleep(150_000)
        exit(0)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
