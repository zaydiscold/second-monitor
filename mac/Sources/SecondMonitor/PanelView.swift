import SecondMonitorCore
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let r = model.status.request { request(r) }
            else if model.status.needsPermission || !CGPreflightScreenCaptureAccess() { permission }
            else if !model.status.viewers.isEmpty { connected }
            else { waiting }
            Divider()
            options
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func request(_ r: Status.Request) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Use this computer as a screen?").font(.title2.bold())
            Text("\(r.name) at \(r.address) wants to show part of your desktop. Allow it only if it shows this number:")
                .foregroundStyle(.secondary)
            Text(r.code).font(.system(size: 52, weight: .semibold, design: .monospaced)).kerning(6)
                .frame(maxWidth: .infinity).padding(.vertical, 6)
            HStack {
                Spacer()
                Button("Don’t Allow") { model.engine.answer(false) }.keyboardShortcut(.cancelAction)
                Button("Allow") { model.engine.answer(true) }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("One permission first").font(.title2.bold())
            Text("macOS has to let Second Monitor read the extra screen. Turn it on under Screen & System Audio Recording, then reopen the app if macOS asks.")
                .foregroundStyle(.secondary)
            Button("Open System Settings") {
                CGRequestScreenCaptureAccess()
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private var connected: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(model.status.viewers) { v in
                VStack(alignment: .leading, spacing: 6) {
                    Text(v.name).font(.title2.bold())
                    Text([v.size, v.delay.map { String(format: "%.0f ms behind", $0) },
                          String(format: "%.1f Mbit/s", v.megabits)].compactMap { $0 }.joined(separator: "   "))
                        .foregroundStyle(.secondary).monospacedDigit()
                    if let p = v.problem { Text(p).foregroundStyle(.red) }
                    HStack {
                        Picker("Position", selection: Binding(get: { v.side }, set: { model.engine.place(v.key, $0) })) {
                            ForEach(Side.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.menu).labelsHidden().fixedSize().accessibilityLabel("Position")
                        Button("Disconnect") { model.engine.disconnect(v.key) }
                    }
                }
            }
            if model.slowBand {
                Text("This Mac is on 2.4 GHz Wi-Fi, which makes the screen lag. Use the 5 GHz network, move closer to the router, or connect a cable.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let u = model.mainURL {
                HStack {
                    Text("Add another screen at \(u)").foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    Button(model.copied ? "Copied" : "Copy") { model.copy(u) }
                }
            }
        }
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On the other computer, open").font(.title2.bold())
            if let p = model.status.problem { Text(p).foregroundStyle(.red) }
            if model.addresses.isEmpty {
                Text("This Mac is not on a network. Join the same Wi-Fi as the other computer, or connect a cable.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.addresses, id: \.ip) { a in
                HStack(alignment: .firstTextBaseline) {
                    Text(model.url(a)).font(.system(size: 19, weight: .medium, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    if a.isCable { Text("cable").foregroundStyle(.secondary) }
                    Button(model.copied ? "Copied" : "Copy") { model.copy(model.url(a)) }
                }
            }
            Text("The browser warns once that it does not know this Mac. That is expected: choose Advanced, then Continue. The connection is still encrypted.")
                .foregroundStyle(.secondary)
            if model.settings.plain, let a = model.addresses.first {
                Text("Without encryption: http://\(a.ip):\(String(model.settings.port + 1))").foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.settings.paired.isEmpty && NSScreen.screensHaveSeparateSpaces {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading) {
                        Text("Windows stop at the edge between screens")
                        Text("To let them cross, turn off “Displays have separate Spaces” under Mission Control, then log out and in.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!)
                    }
                }
            }
            Toggle("Start at login", isOn: Binding(get: { model.atLogin }, set: model.setAtLogin))
            Toggle(isOn: Binding(get: { model.settings.plain }, set: { on in model.change { $0.plain = on } })) {
                Text("Also allow connections without encryption")
                Text("Only if that browser refuses to continue past the warning. Others on the same Wi-Fi could then watch.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.settings.paired.isEmpty {
                HStack {
                    Text("Allowed computers: \(model.settings.paired.count)").foregroundStyle(.secondary)
                    Button("Forget All") { model.engine.forgetAll() }
                }
            }
        }
    }
}
