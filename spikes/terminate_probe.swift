// Throwaway: after NSRunningApplication.terminate(), how soon do `isTerminated` and `kill(pid, 0)`
// agree that the app is gone? A false "still running" alert at 5 s is the risk this rules out.
import AppKit

let matches = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit")
guard let app = matches.first else {
    print("TextEdit not running")
    exit(2)
}
let pid = app.processIdentifier
let sent = app.terminate()
print("terminate sent=\(sent) pid=\(pid)")
for step in 1...100 {
    let terminated = app.isTerminated
    let killAlive = kill(pid, 0) == 0
    if terminated || !killAlive {
        print("gone at ~\(step * 100) ms: isTerminated=\(terminated) killAlive=\(killAlive)")
        exit(0)
    }
    usleep(100_000)
}
print("still there after 10 s")
exit(1)
