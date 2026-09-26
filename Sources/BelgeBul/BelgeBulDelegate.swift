import AppKit
import SwiftUI

@MainActor
final class BelgeBulDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var panel: FloatingSearchPanel?
    private var hotKey: GlobalHotKey?
    private var statusItem: NSStatusItem?
    private var outsideClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        NSWindow.allowsAutomaticWindowTabbing = false
        let content = NSHostingView(rootView: ContentView().environmentObject(model).preferredColorScheme(.light).tint(AppTheme.accent))
        let panel = FloatingSearchPanel(content: content)
        self.panel = panel
        model.presentingWindow = panel
        installApplicationMenu()
        installStatusMenu()
        registerShortcut()
        showSearch()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSearch()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKey = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    @objc func showSearch() {
        guard let panel else { return }
        panel.showForSearch()
        model.catchUpAfterActivation()
        startOutsideClickMonitor()
        // An attached folder picker or warning sheet keeps keyboard focus.
        guard panel.attachedSheet == nil else { return }
        DispatchQueue.main.async { [weak self] in self?.model.focusSearch = true }
    }

    private func toggleSearch() {
        if let panel, panel.isVisible, !NSApp.isHidden { hideSearch() } else { showSearch() }
    }

    /// Clicks in other apps hide the panel; search, results and preview stay for the next ⌥S.
    private func startOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                guard panel.isVisible else { self.stopOutsideClickMonitor(); return }
                // Keep the panel while the folder picker or a warning sheet is open.
                guard panel.attachedSheet == nil else { return }
                self.hideSearch()
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }

    private func registerShortcut() {
        do {
            hotKey = try GlobalHotKey { [weak self] in self?.toggleSearch() }
            model.shortcutError = nil
        } catch {
            model.shortcutError = error.localizedDescription
        }
    }

    private func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: "BelgeBul")
        item.button?.toolTip = "BelgeBul · Option+S"
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "BelgeBul’u Göster · ⌥S", action: #selector(showSearch), keyEquivalent: "")
        show.target = self
        let hide = menu.addItem(withTitle: "Pencereyi Gizle", action: #selector(hideSearch), keyEquivalent: "")
        hide.target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "BelgeBul’dan Çık", action: #selector(quitApplication), keyEquivalent: "")
        quit.target = self
        item.menu = menu
        statusItem = item
    }

    @objc private func hideSearch() { panel?.orderOut(nil); stopOutsideClickMonitor() }
    @objc private func quitApplication() { NSApp.terminate(nil) }

    @objc private func chooseFolder() { showSearch(); model.addFolder() }
    @objc private func scanFolders() { model.scan() }

    private func installApplicationMenu() {
        let bar = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        func ownItem(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = self
        }
        let app = submenu("BelgeBul")
        app.addItem(withTitle: "BelgeBul Hakkında", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "BelgeBul’u Gizle", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        ownItem(app, "BelgeBul’dan Çık", #selector(quitApplication), "q")

        let file = submenu("Dosya")
        ownItem(file, "BelgeBul’u Göster · ⌥S", #selector(showSearch))
        ownItem(file, "Klasör Ekle…", #selector(chooseFolder), "o")
        ownItem(file, "Klasörleri Tara", #selector(scanFolders), "r")
        file.addItem(.separator())
        file.addItem(withTitle: "Pencereyi Kapat", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu("Düzen")
        edit.addItem(withTitle: "Geri Al", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Yinele", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Kes", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopyala", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Yapıştır", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Tümünü Seç", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        ownItem(edit, "Belgelerde Bul", #selector(showSearch), "f")

        let window = submenu("Pencere")
        window.addItem(withTitle: "Küçült", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window
        NSApp.mainMenu = bar
    }
}
