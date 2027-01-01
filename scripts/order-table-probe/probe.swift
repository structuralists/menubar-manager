// Finds out which permission macOS wants before an app may change the menu bar's order table.
// It adds one entry for an app that doesn't exist, checks that the entry arrived, and removes it again.
// No icon moves. Run it with run.sh: started from a terminal directly, it would use the terminal's permissions.
import AppKit
import ApplicationServices

let domain = (NSHomeDirectory() + "/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar") as CFString
let key = "TrailingItemPreferredPositions" as CFString
let entry = "status:menubar-manager-probe::Item-0"

func table() -> [String: Any]? {
    CFPreferencesAppSynchronize(domain)
    return CFPreferencesCopyAppValue(key, domain) as? [String: Any]
}

// A new process, so that the answer isn't this process's own copy.
func seenByANewProcess() -> Bool {
    let child = Process()
    child.executableURL = Bundle.main.executableURL
    child.arguments = ["--contains-entry"]
    guard (try? child.run()) != nil else { return false }
    child.waitUntilExit()
    return child.terminationStatus == 0
}

func write(_ table: [String: Any]) -> Bool {
    CFPreferencesSetAppValue(key, table as CFDictionary, domain)
    return CFPreferencesAppSynchronize(domain)
}

if CommandLine.arguments.contains("--contains-entry") { exit(table()?[entry] != nil ? 0 : 1) }

var lines = ["macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
             "Accessibility (\"Device Control and Data Access\") granted: \(AXIsProcessTrusted())"]
let start = Date()
if let before = table() {
    lines.append("read the table: yes, \(before.count) entries")
    var changed = before
    changed[entry] = 1_000_000
    let accepted = write(changed)
    lines.append("write accepted: \(accepted), arrived: \(seenByANewProcess())")
    var after = table() ?? before
    after[entry] = nil
    _ = write(after)
    lines.append("entry removed again: \(!seenByANewProcess())")
} else {
    lines.append("read the table: NO")
}
lines.append(String(format: "took %.1f s (long means macOS showed a question)", Date().timeIntervalSince(start)))
let out = URL(fileURLWithPath: CommandLine.arguments.last!)
try? (lines.joined(separator: "\n") + "\n").write(to: out, atomically: true, encoding: .utf8)
if !AXIsProcessTrusted() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
}
