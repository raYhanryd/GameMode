// Throwaway: read the rows of an ALREADY OPEN status menu (no press, no click).
// Usage: ax_rows <pid>
import ApplicationServices
import Foundation

guard CommandLine.arguments.count > 1, let pid = Int32(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: ax_rows <pid>\n".utf8))
    exit(2)
}

let app = AXUIElementCreateApplication(pid)

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

var bars: [AXUIElement] = []
if let extras = attribute(app, kAXExtrasMenuBarAttribute as String) { bars.append(extras as! AXUIElement) }
if let children = attribute(app, kAXChildrenAttribute as String) as? [AXUIElement] {
    for child in children where (attribute(child, kAXRoleAttribute as String) as? String) == kAXMenuBarRole as String {
        bars.append(child)
    }
}
print("bars=\(bars.count)")
for bar in bars {
    guard let items = attribute(bar, kAXChildrenAttribute as String) as? [AXUIElement] else {
        print("  (bar has no children)")
        continue
    }
    print("  bar items=\(items.count)")
    for item in items {
        let label = (attribute(item, kAXDescriptionAttribute as String) as? String ?? "")
            + (attribute(item, kAXTitleAttribute as String) as? String ?? "")
        var where_ = ""
        if let p = attribute(item, kAXPositionAttribute as String), let s = attribute(item, kAXSizeAttribute as String) {
            var point = CGPoint.zero, size = CGSize.zero
            if AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) {
                where_ = " at (\(Int(point.x)),\(Int(point.y))) \(Int(size.width))x\(Int(size.height))"
            }
        }
        print("item label=\(label)\(where_)")
        guard let menus = attribute(item, kAXChildrenAttribute as String) as? [AXUIElement] else {
            print("  (no menu exposed)")
            continue
        }
        for menu in menus {
            guard let rows = attribute(menu, kAXChildrenAttribute as String) as? [AXUIElement] else { continue }
            for row in rows {
                var title = attribute(row, kAXTitleAttribute as String) as? String ?? "<none>"
                let hidden = (attribute(row, kAXHiddenAttribute as String) as? Bool) ?? false
                let enabled = (attribute(row, kAXEnabledAttribute as String) as? Bool) ?? true
                if hidden { title = "[hidden] " + title }
                if !enabled { title = "[disabled] " + title }
                print("row: \(title)")
                if let nested = attribute(row, kAXChildrenAttribute as String) as? [AXUIElement], !nested.isEmpty {
                    for submenu in nested {
                        guard let actions = attribute(submenu, kAXChildrenAttribute as String) as? [AXUIElement] else { continue }
                        for action in actions {
                            if let text = attribute(action, kAXTitleAttribute as String) as? String, !text.isEmpty {
                                print("    action=\(text)")
                            }
                        }
                    }
                }
            }
        }
    }
}
