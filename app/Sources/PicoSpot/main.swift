import AppKit

// Minimal AppKit entry point stub.
// Implement AppDelegate and macOS shell per specs/03-macos-shell.md (Ticket T5).
@main
enum PicoSpotMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
