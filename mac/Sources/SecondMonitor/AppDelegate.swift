import AppKit
import CoreWLAN
import SecondMonitorCore
import ServiceManagement
import SwiftUI

@MainActor final class Model: ObservableObject {
    @Published var status = Status()
    @Published var settings = HostSettings()
    @Published var addresses: [Nearby.Address] = []
    @Published var atLogin = SMAppService.mainApp.status == .enabled
    @Published var copied = false
    @Published var slowBand = false   // on 2.4 GHz Wi-Fi: narrow, shared with everything, and the usual cause of delay
    let engine: Engine

    init(engine: Engine) {
        self.engine = engine
        settings = engine.current
        refresh()
    }

    func refresh() {
        let now = Nearby.addresses()
        if now != addresses { addresses = now }
        let slow = CWWiFiClient.shared().interface()?.wlanChannel()?.channelBand == .band2GHz
        if slow != slowBand { slowBand = slow }
    }
    func url(_ a: Nearby.Address) -> String { "https://\(a.ip):\(settings.port)" }
    var mainURL: String? { (addresses.first { !$0.isCable } ?? addresses.first).map(url) }

    func change(_ f: @escaping (inout HostSettings) -> Void) {
        f(&settings)
        engine.update(f)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.copied = false }
    }

    func setAtLogin(_ on: Bool) {
        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { NSLog("login item: \(error)") }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: Model!
    private var item: NSStatusItem!
    private var window: NSWindow?
    private var activity: NSObjectProtocol?
    private var watch: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        let store: Store
        // a second copy for tests keeps its own settings
        let folder = ProcessInfo.processInfo.environment["SM_FOLDER"].map { URL(fileURLWithPath: $0) }
        do { store = try Store(folder: folder) } catch {
            NSAlert(error: error).runModal()
            return NSApp.terminate(nil)
        }
        let engine = Engine(store: store)
        model = Model(engine: engine)
        engine.onStatus = { s in DispatchQueue.main.async { self.show(s) } }
        engine.start()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "Second Monitor")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        // Networks come and go; keep the shown address right.
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in
                let settings = engine.current
                if settings != self.model.settings { self.model.settings = settings }
                self.model.refresh()
                if self.model.status.needsPermission, CGPreflightScreenCaptureAccess() { engine.retry() }
            }
        }
        let atLogin = (NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem)
        if !atLogin { openWindow() }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { openWindow(); return true }
    func applicationWillTerminate(_ note: Notification) { model?.engine.stop() }

    private func show(_ s: Status) {
        let asked = s.request != nil && model.status.request == nil
        let wasOn = !model.status.viewers.isEmpty
        model.status = s
        model.settings = model.engine.current
        if asked { openWindow(); NSSound(named: "Glass")?.play() }
        let on = !s.viewers.isEmpty
        guard on != wasOn else { return }
        item.button?.image = NSImage(systemSymbolName: on ? "display.2" : "display", accessibilityDescription: "Second Monitor")
        if on {  // full speed while someone is watching
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical], reason: "Showing a second monitor")
        } else if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    @objc func openWindow() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: PanelView(model: model)))
            w.title = "Second Monitor"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        model.refresh()
        // Not on the extra screen, where nobody could answer a request yet.
        if let w = window, let main = NSScreen.screens.first, w.screen != main { w.setFrameOrigin(
            NSPoint(x: main.frame.midX - w.frame.width / 2, y: main.frame.midY - w.frame.height / 2)) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        model.refresh()
        let s = model.status
        func add(_ t: String, _ action: Selector?, on: Bool = false) {
            let i = NSMenuItem(title: t, action: action, keyEquivalent: "")
            i.target = self
            i.state = on ? .on : .off
            menu.addItem(i)
        }
        for v in s.viewers {
            add("\(v.name)\(v.size.map { ", \($0)" } ?? "")", nil)
            let sub = NSMenu()
            for side in Side.allCases {
                let i = NSMenuItem(title: side.title, action: #selector(pickSide(_:)), keyEquivalent: "")
                i.target = self
                i.representedObject = [v.key, side.rawValue]
                i.state = v.side == side ? .on : .off
                sub.addItem(i)
            }
            sub.addItem(.separator())
            let off = NSMenuItem(title: "Disconnect", action: #selector(disconnect(_:)), keyEquivalent: "")
            off.target = self
            off.representedObject = v.key
            sub.addItem(off)
            menu.items.last?.submenu = sub
        }
        if s.viewers.isEmpty { add(s.problem ?? "Waiting for another computer", nil) }
        if let u = model.mainURL { add("Copy \(u)", #selector(copyURL)) }
        menu.addItem(.separator())
        add("Open Second Monitor", #selector(openWindow))
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func disconnect(_ i: NSMenuItem) { model.engine.disconnect(i.representedObject as? String) }
    @objc private func copyURL() { if let u = model.mainURL { model.copy(u) } }
    @objc private func pickSide(_ i: NSMenuItem) {
        if let a = i.representedObject as? [String], let s = Side(rawValue: a[1]) { model.engine.place(a[0], s) }
    }
}

extension Side {
    var title: String {
        switch self {
        case .left: "On the left"
        case .right: "On the right"
        case .above: "Above"
        case .below: "Below"
        }
    }
}
