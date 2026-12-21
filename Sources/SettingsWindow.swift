// SettingsWindow.swift — 设置窗口（原生通透 macOS 窗口，自适应浅色 / 深色模式）

import AppKit
import SwiftUI

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {

    static let shared = SettingsWindow()

    private var window: NSWindow?

    private override init() { super.init() }

    var isVisible: Bool { window?.isVisible ?? false }

    func show(tab: SettingsTab? = nil) {
        if let tab {
            AppModel.shared.selectedTab = tab
        }
        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
            AppModel.shared.start()
            return
        }
        build()
    }

    private func build() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cap = UserDefaults.standard.double(forKey: "windowHeightCap")
        let maxH = (cap > 0 ? cap : screen.height - 64)
        let width: CGFloat = 900
        let height = max(560, min(640, maxH))

        let size = NSSize(width: width, height: height)
        let w = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = "NearbyPass"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.backgroundColor = .clear
        w.isOpaque = false
        w.minSize = NSSize(width: 830, height: 540)

        let host = NSHostingView(rootView: SettingsView())
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        w.contentView = host
        w.center()

        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
        AppModel.shared.start()
        Log.info("设置窗口已打开（Liquid Glass 自适应外观）")
    }

    func windowWillClose(_ notification: Notification) {
        // 窗口关掉就停掉每秒轮询，回到常驻时的低占用
        AppModel.shared.stop()
    }
}
