// Throwaway: open a status item's menu without a human click, so the menu-open gate can be
// measured. Usage: status_click <pid> | status_click escape
import ApplicationServices
import Foundation

// AX_DELAY_MS controls how long the tool waits for the menu after pressing it, so a caller can
// read the rows before the 1 s two-pose report lands.
let axDelayMs = Int(ProcessInfo.processInfo.environment["AX_DELAY_MS"] ?? "") ?? 1200

func postMouseClick(at point: CGPoint) {
    let source = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80_000)
    CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80_000)
    CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}

func pressEscape() {
    let source = CGEventSource(stateID: .hidSystemState)
    CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: true)?.post(tap: .cghidEventTap)
    CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: false)?.post(tap: .cghidEventTap)
}

let arguments = CommandLine.arguments
if arguments.count > 1, arguments[1] == "escape" {
    pressEscape()
    exit(0)
}
if arguments.count > 3, arguments[1] == "click", let x = Double(arguments[2]), let y = Double(arguments[3]) {
    postMouseClick(at: CGPoint(x: x, y: y))
    print("clicked \(x),\(y)")
    exit(0)
}
guard arguments.count > 1, let pid = Int32(arguments[1]) else {
    FileHandle.standardError.write(Data("usage: status_click <pid> | status_click escape\n".utf8))
    exit(2)
}
print("trusted=\(AXIsProcessTrusted())")

// Accessibility path first: an app's extras menu bar.
let app = AXUIElementCreateApplication(pid)
var appChildren: CFTypeRef?
if AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &appChildren) == .success,
   let children = appChildren as? [AXUIElement] {
    for child in children {
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(child, kAXSubroleAttribute as CFString, &subrole)
        print("child role=\(role as? String ?? "?") subrole=\(subrole as? String ?? "?")")
    }
}
var extras: CFTypeRef?
let extrasResult = AXUIElementCopyAttributeValue(app, kAXExtrasMenuBarAttribute as CFString, &extras)
var bars: [AXUIElement] = []
if extrasResult == .success, let bar = extras { bars.append(bar as! AXUIElement) }
if let children = appChildren as? [AXUIElement] {
    for child in children {
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
        if (role as? String) == kAXMenuBarRole as String { bars.append(child) }
    }
}
for bar in bars {
    var children: CFTypeRef?
    guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
          let items = children as? [AXUIElement]
    else { continue }
    print("menu bar has \(items.count) items")
    for item in items {
        var role: CFTypeRef?
        var description: CFTypeRef?
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &role)
        AXUIElementCopyAttributeValue(item, kAXDescriptionAttribute as CFString, &description)
        AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &title)
        let label = "\(description as? String ?? "")\(title as? String ?? "")"
        print("  item role=\(role as? String ?? "?") label=\(label)")
        if label.contains("GameMode") {
            let press = AXUIElementPerformAction(item, kAXPressAction as CFString)
            print("ax press=\(press.rawValue)")
            // status_click <pid> press <row title>  — open the menu, then press one of its rows.
            if let flag = arguments.firstIndex(of: "press"), arguments.count > flag + 1 {
                let wanted = arguments[flag + 1]
                usleep(useconds_t(axDelayMs) * 1000)
                var menuChildren: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &menuChildren) == .success,
                   let menus = menuChildren as? [AXUIElement] {
                    for menu in menus {
                        var entries: CFTypeRef?
                        guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &entries) == .success,
                              let rows = entries as? [AXUIElement]
                        else { continue }
                        // Rows first, then one nested level: a row's actions live in its submenu.
                        var candidates: [(AXUIElement, String)] = []
                        for row in rows {
                            var title: CFTypeRef?
                            AXUIElementCopyAttributeValue(row, kAXTitleAttribute as CFString, &title)
                            if let text = title as? String, !text.isEmpty { candidates.append((row, text)) }
                            var submenu: CFTypeRef?
                            if AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &submenu) == .success,
                               let nested = submenu as? [AXUIElement] {
                                for menu in nested {
                                    var actions: CFTypeRef?
                                    guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &actions) == .success,
                                          let entries = actions as? [AXUIElement] else { continue }
                                    for entry in entries {
                                        var entryTitle: CFTypeRef?
                                        AXUIElementCopyAttributeValue(entry, kAXTitleAttribute as CFString, &entryTitle)
                                        if let text = entryTitle as? String, !text.isEmpty { candidates.append((entry, text)) }
                                    }
                                }
                            }
                        }
                        for (element, text) in candidates where text.contains(wanted) {
                            let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
                            print("row pressed=\(result.rawValue) title=\(text)")
                            exit(result == .success ? 0 : 1)
                        }
                    }
                }
                print("row not found: \(wanted)")
                exit(1)
            }
            if arguments.contains("rows") {
                usleep(useconds_t(axDelayMs) * 1000)
                var menuChildren: CFTypeRef?
                if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &menuChildren) == .success,
                   let menus = menuChildren as? [AXUIElement] {
                    for menu in menus {
                        var entries: CFTypeRef?
                        guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &entries) == .success,
                              let rows = entries as? [AXUIElement]
                        else { continue }
                        for row in rows {
                            var role: CFTypeRef?
                            var title: CFTypeRef?
                            AXUIElementCopyAttributeValue(row, kAXRoleAttribute as CFString, &role)
                            AXUIElementCopyAttributeValue(row, kAXTitleAttribute as CFString, &title)
                            print("row role=\(role as? String ?? "?") title=\(title as? String ?? "<none>")")
                            var submenu: CFTypeRef?
                            if AXUIElementCopyAttributeValue(row, kAXChildrenAttribute as CFString, &submenu) == .success,
                               let nested = submenu as? [AXUIElement], !nested.isEmpty {
                                for menu in nested {
                                    var actions: CFTypeRef?
                                    guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &actions) == .success,
                                          let entries = actions as? [AXUIElement] else { continue }
                                    for entry in entries {
                                        var entryTitle: CFTypeRef?
                                        AXUIElementCopyAttributeValue(entry, kAXTitleAttribute as CFString, &entryTitle)
                                        if let text = entryTitle as? String, !text.isEmpty {
                                            print("    action=\(text)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else {
                    print("menu not exposed in AX")
                }
            }
            exit(press == .success ? 0 : 1)
        }
    }
}
print("no pressable status item (extras result \(extrasResult.rawValue)); falling back to a click")

// Fallback: the status item owns a window at the status-bar level. Click its centre.
guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
    print("no window list")
    exit(1)
}
if arguments.contains("list") {
    print("total windows=\(windows.count)")
    for window in windows.prefix(8) {
        let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
        let pidValue = (window[kCGWindowOwnerPID as String] as? Int32) ?? -999
        let layer = (window[kCGWindowLayer as String] as? Int) ?? -999
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
        print("  \(owner)/\(pidValue) layer=\(layer) bounds=\(bounds)")
    }
    for window in windows {
        let owner = (window[kCGWindowOwnerPID as String] as? Int32) ?? -999
        let layer = (window[kCGWindowLayer as String] as? Int) ?? -999
        let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
        let name = window[kCGWindowOwnerName as String] as? String ?? "?"
        if owner == pid || (layer == 25 && bounds["Y"] == 0) {
            print("owner=\(name)/\(owner) layer=\(layer) bounds=\(bounds)")
        }
    }
    exit(0)
}

for window in windows {
    guard (window[kCGWindowOwnerPID as String] as? Int32) == pid,
          (window[kCGWindowLayer as String] as? Int) == 25,
          let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
          let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"]
    else { continue }
    let point = CGPoint(x: x + width / 2, y: y + height / 2)
    print("status window at \(point)")
    postMouseClick(at: point)
    exit(0)
}
print("no status window for pid \(pid)")
exit(1)
