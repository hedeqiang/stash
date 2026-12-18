import AppKit

func L(_ en: String, _ zh: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}

@main
@MainActor
final class App: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    func applicationDidFinishLaunching(_ notification: Notification) {
        status.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Stash")
        let menu = NSMenu()
        menu.addItem(withTitle: L("About Stash", "关于 Stash"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(withTitle: L("Quit Stash", "退出 Stash"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }
}
