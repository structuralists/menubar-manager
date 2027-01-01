import AppKit

@main
enum FrostMain {
    static func main() {
        // For scripts/release.sh: getting here means the app and its frameworks load. Nothing is opened.
        if CommandLine.arguments.dropFirst() == ["--check-launch"] { return }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
    }
}
