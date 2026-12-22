import AppKit

// A second copy would only fight over the port; show the first one instead.
// Copies for tests have settings and a port of their own.
let me = Bundle.main.bundleIdentifier ?? ""
if ProcessInfo.processInfo.environment["SM_FOLDER"] == nil, !me.isEmpty, let other = NSRunningApplication.runningApplications(withBundleIdentifier: me)
    .first(where: { $0 != .current }) {
    other.activate()
    exit(0)
}
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
