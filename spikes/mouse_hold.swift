// Throwaway: press the mouse button down at a point and leave it down (or release it),
// so the status menu stays in its tracking loop while another process reads the rows.
// Usage: mouse_hold down <x> <y> | mouse_hold up <x> <y>
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count > 3, args[1] == "down" || args[1] == "up",
      let x = Double(args[2]), let y = Double(args[3]) else {
    FileHandle.standardError.write(Data("usage: mouse_hold down|up <x> <y>\n".utf8))
    exit(2)
}
let source = CGEventSource(stateID: .hidSystemState)
let point = CGPoint(x: x, y: y)
CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
    .post(tap: .cghidEventTap)
usleep(50_000)
let type: CGEventType = args[1] == "down" ? .leftMouseDown : .leftMouseUp
CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
    .post(tap: .cghidEventTap)
print("\(args[1]) \(x),\(y)")
