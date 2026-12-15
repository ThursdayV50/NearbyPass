// AX.swift — 辅助功能（Accessibility）封装
//
// Phase 0 已验证：
//   · SecurityAgent 的授权弹窗 AX 树完整可读可写
//   · loginwindow 的锁屏密码框 AX 树完整可读可写
//   两者都是 AXTextField + AXSubrole=AXSecureTextField
import Foundation
import ApplicationServices
import AppKit

enum AX {

    // MARK: - 权限

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 弹出系统的辅助功能授权引导
    static func promptTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    // MARK: - 基础读写

    static func app(_ pid: pid_t) -> AXUIElement {
        AXUIElementCreateApplication(pid)
    }

    static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    static func string(_ el: AXUIElement, _ name: String) -> String? {
        attr(el, name) as? String
    }

    static func role(_ el: AXUIElement) -> String {
        string(el, kAXRoleAttribute as String) ?? ""
    }

    static func subrole(_ el: AXUIElement) -> String {
        string(el, kAXSubroleAttribute as String) ?? ""
    }

    static func label(_ el: AXUIElement) -> String {
        // 按钮的可见文字有时在 description，有时在 title
        let d = string(el, kAXDescriptionAttribute as String) ?? ""
        if !d.isEmpty { return d }
        return string(el, kAXTitleAttribute as String) ?? ""
    }

    static func isFocused(_ el: AXUIElement) -> Bool {
        (attr(el, kAXFocusedAttribute as String) as? Bool) ?? false
    }

    static func isEnabled(_ el: AXUIElement) -> Bool {
        (attr(el, kAXEnabledAttribute as String) as? Bool) ?? true
    }

    static func isMinimized(_ el: AXUIElement) -> Bool {
        (attr(el, kAXMinimizedAttribute as String) as? Bool) ?? false
    }

    static func characterCount(_ el: AXUIElement) -> Int? {
        attr(el, kAXNumberOfCharactersAttribute as String) as? Int
    }

    static func placeholder(_ el: AXUIElement) -> String? {
        string(el, kAXPlaceholderValueAttribute as String)
    }

    static func windows(for pid: pid_t) -> [AXUIElement] {
        let app = self.app(pid)
        var list = (attr(app, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
        for key in [kAXFocusedWindowAttribute as String, kAXMainWindowAttribute as String] {
            guard let raw = attr(app, key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { continue }
            let win = raw as! AXUIElement
            if !list.contains(where: { CFEqual($0, win) }) {
                list.append(win)
            }
        }
        return list
    }

    /// 收集窗口内的 Sheet 与 Popover（同时兼容 AppKit AXSheets 属性与 SwiftUI 嵌套弹窗）
    static func sheetsAndPopovers(in window: AXUIElement, maxDepth: Int = 4) -> [AXUIElement] {
        var found: [AXUIElement] = []
        func appendUnique(_ el: AXUIElement) {
            if !found.contains(where: { CFEqual($0, el) }) {
                found.append(el)
            }
        }
        if let sheets = attr(window, "AXSheets") as? [AXUIElement] {
            sheets.forEach(appendUnique)
        }
        let skipRoles: Set<String> = ["AXTable", "AXOutline", "AXWebArea"]
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var head = 0
        while head < queue.count && head < 240 {
            let (cur, depth) = queue[head]
            head += 1
            let r = role(cur)
            if depth > 0 && (r == kAXSheetRole as String || r == kAXPopoverRole as String) {
                appendUnique(cur)
                continue
            }
            guard depth < maxDepth, !skipRoles.contains(r) else { continue }
            for child in children(cur) {
                queue.append((child, depth + 1))
            }
        }
        return found
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var p = CGPoint.zero
        var s = CGSize.zero
        if let raw = attr(el, kAXPositionAttribute as String), CFGetTypeID(raw) == AXValueGetTypeID() {
            AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgPoint, &p)
        } else {
            return nil
        }
        if let raw = attr(el, kAXSizeAttribute as String), CFGetTypeID(raw) == AXValueGetTypeID() {
            AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgSize, &s)
        }
        return CGRect(origin: p, size: s)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    }

    /// 广度优先遍历整棵子树（可跳过列表/网页等巨型容器，避免在 SwiftUI 大窗口里提前撞到遍历上限）
    static func all(_ root: AXUIElement, limit: Int = 2000, skipChildrenOfRoles: Set<String> = []) -> [AXUIElement] {
        var out: [AXUIElement] = []
        out.reserveCapacity(min(limit, 256))
        var queue: [AXUIElement] = [root]
        var head = 0
        while head < queue.count && out.count < limit {
            let cur = queue[head]
            head += 1
            out.append(cur)
            if !skipChildrenOfRoles.isEmpty && skipChildrenOfRoles.contains(role(cur)) {
                continue
            }
            queue.append(contentsOf: children(cur))
        }
        return out
    }

    // MARK: - 语义查询

    /// 某个进程里所有安全输入框（密码框）
    static func secureFields(pid: pid_t) -> [AXUIElement] {
        all(app(pid)).filter { subrole($0) == "AXSecureTextField" }
    }

    /// 某个进程里所有按钮，附可见文字
    static func buttons(pid: pid_t) -> [(el: AXUIElement, label: String)] {
        all(app(pid))
            .filter { role($0) == kAXButtonRole as String }
            .map { (el: $0, label: label($0)) }
    }

    /// 某个进程里所有静态文本（用来判断弹窗内容类型）
    static func staticTexts(pid: pid_t) -> [String] {
        all(app(pid))
            .filter { role($0) == kAXStaticTextRole as String }
            .compactMap { string($0, kAXValueAttribute as String) }
            .filter { !$0.isEmpty }
    }

    /// 顶层窗口数（用来判断弹窗是否还在）
    static func windowCount(pid: pid_t) -> Int {
        (attr(app(pid), kAXWindowsAttribute as String) as? [AXUIElement])?.count ?? 0
    }

    // MARK: - 写入

    @discardableResult
    static func focus(_ el: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    /// 直接把文本写进输入框。Phase 0 已验证对 NSSecureTextField 有效。
    @discardableResult
    static func setValue(_ el: AXUIElement, _ value: String) -> AXError {
        AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, value as CFString)
    }

    @discardableResult
    static func press(_ el: AXUIElement) -> AXError {
        AXUIElementPerformAction(el, kAXPressAction as CFString)
    }

    /// 按可见文字找按钮并点击
    @discardableResult
    static func pressButton(pid: pid_t, label wanted: String) -> Bool {
        guard let target = buttons(pid: pid).first(where: { $0.label == wanted }) else {
            return false
        }
        return press(target.el) == .success
    }

    // MARK: - 窗口作用域（弹窗可能有多个，按进程搜会串窗）

    /// 找到含密码框的那个窗口根元素；找不到就返回 nil
    static func authWindow(pid: pid_t) -> AXUIElement? {
        let app = self.app(pid)
        guard let wins = attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        for w in wins where !secureFields(in: w).isEmpty { return w }
        return nil
    }

    static func secureFields(in root: AXUIElement) -> [AXUIElement] {
        all(root).filter { role($0) == "AXTextField" && subrole($0) == "AXSecureTextField" }
    }

    /// 只在该窗口子树里找按钮
    static func buttons(in root: AXUIElement) -> [(el: AXUIElement, label: String)] {
        all(root).filter { role($0) == "AXButton" }.map { (el: $0, label: label($0)) }
    }

    /// 密码框里是否已经有内容（用户手动输入过）
    static func fieldHasText(_ el: AXUIElement) -> Bool {
        if let n = attr(el, kAXNumberOfCharactersAttribute) as? Int, n > 0 { return true }
        if let s = string(el, kAXValueAttribute), !s.isEmpty { return true }
        return false
    }

    /// 当前系统焦点元素，用于注入前的安全校验
    static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &v) == .success,
              let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    static func pidOf(_ el: AXUIElement) -> pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(el, &p)
        return p
    }
}
