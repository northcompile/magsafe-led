import Combine
import ServiceManagement
import SwiftUI

private let statePath = "/Library/Application Support/MagsafeLED/state"
private let servicePath = "/Library/PrivilegedHelperTools/magsafe-led"
private let sessionsPath = "/var/run/magsafe-led"
private let claudeSettingsPath = NSHomeDirectory() + "/.claude/settings.json"
private let changedNotification = "local.magsafe-led.changed"
private let blinkStopNotification = "local.magsafe-led.blink-stop"
private let menuBarKey = "hideInMenuBar"

/// Raw values are the letters stored in the state file.
enum LEDStyle: String, CaseIterable {
    case color = "c", dark = "d"

    init(fileContents: String) {
        // Earlier versions stored "<mode> <style>", where style 2 was the colored one.
        self = LEDStyle(rawValue: String(fileContents.prefix(1)))
            ?? (fileContents.dropFirst(2).first == "2" ? .color : .dark)
    }

    var title: String {
        switch self {
        case .color: "Color"
        case .dark: "Dark"
        }
    }

    var detail: String {
        switch self {
        case .color: "Green.\nOrange while Claude is working."
        case .dark: "Always off.\nPlays a light melody when Claude finishes."
        }
    }
}

@MainActor
final class LEDModel: ObservableObject {
    @Published private(set) var installed = false
    @Published private(set) var needsUpdate = false
    @Published private(set) var style = LEDStyle.dark
    /// Color style only: LED off while Claude is not open.
    @Published private(set) var offWhenClosed = false
    /// Color style only: plays the melody between orange and green.
    @Published private(set) var playsMelody = false
    /// All hooks are in the settings of Claude Code.
    @Published private(set) var claudeConnected = false
    @Published private(set) var installing = false
    @Published private(set) var opensAtLogin = false
    /// On: a bulb in the menu bar, and the app keeps running without a window. Off: closing the window quits.
    @Published var hidesInMenuBar = UserDefaults.standard.bool(forKey: menuBarKey) {
        didSet { UserDefaults.standard.set(hidesInMenuBar, forKey: menuBarKey) }
    }
    @Published var error: String?
    private let claudeHooks = ClaudeHooks(path: claudeSettingsPath)

    init() {
        refresh()
        // Also follows changes made with the command-line tool.
        var token: Int32 = 0
        notify_register_dispatch(changedNotification, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        let state = try? String(contentsOfFile: statePath, encoding: .utf8)
        installed = state != nil
        if installed, let bundled = Bundle.main.path(forResource: "magsafe-led", ofType: nil) {
            needsUpdate = !FileManager.default.contentsEqual(atPath: bundled, andPath: servicePath)
        }
        style = LEDStyle(fileContents: state ?? "")
        let options = (state ?? "").dropFirst().prefix { "om".contains($0) }
        offWhenClosed = options.contains("o")
        playsMelody = options.contains("m")
        claudeConnected = claudeHooks.isConnected
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setStyle(_ style: LEDStyle) { save(style, offWhenClosed: offWhenClosed, playsMelody: playsMelody) }

    func setOffWhenClosed(_ on: Bool) { save(style, offWhenClosed: on, playsMelody: playsMelody) }

    func setPlaysMelody(_ on: Bool) { save(style, offWhenClosed: offWhenClosed, playsMelody: on) }

    /// Quitting the app gives the LED back to macOS, opening it takes the LED again. The other settings are kept.
    func setActive(_ active: Bool) {
        // Read again: the command-line tool may have changed the style.
        refresh()
        guard installed else { return }
        save(style, offWhenClosed: offWhenClosed, playsMelody: playsMelody, active: active)
    }

    private func save(_ style: LEDStyle, offWhenClosed: Bool, playsMelody: Bool, active: Bool = true) {
        error = nil
        do {
            // Written in place: the folder belongs to root, and the service may read at any moment.
            let file = try FileHandle(forWritingTo: URL(fileURLWithPath: statePath))
            defer { try? file.close() }
            let data = Data("\(style.rawValue)\(offWhenClosed ? "o" : "")\(playsMelody ? "m" : "")\(active ? "" : "q")\n".utf8)
            try file.write(contentsOf: data)
            try file.truncate(atOffset: UInt64(data.count))
            notify_post(blinkStopNotification)
            notify_post(changedNotification)
        } catch {
            self.error = "Could not save the setting: \(error.localizedDescription)"
        }
        refresh()
    }

    func setClaudeConnected(_ on: Bool) {
        error = nil
        do {
            try claudeHooks.setConnected(on)
            if !on { forgetSessions() }
        } catch {
            self.error = "Could not change ~/.claude/settings.json: \(error.localizedDescription)"
        }
        refresh()
    }

    /// Without hooks nothing reports the end of a session that works right now, and the LED would stay orange.
    private func forgetSessions() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sessionsPath)) ?? []
        for name in names where !name.hasPrefix(".") {
            try? FileManager.default.removeItem(atPath: sessionsPath + "/" + name)
        }
        notify_post(changedNotification)
    }

    func setOpensAtLogin(_ on: Bool) {
        error = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "Could not change the login item: \(error.localizedDescription)"
        }
        refresh()
    }

    /// Runs the bundled installer; macOS shows its own password dialog.
    func install() {
        guard let script = Bundle.main.path(forResource: "install-service", ofType: "sh") else { return }
        error = nil
        installing = true
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script \"/bin/bash \" & quoted form of item 1 of argv & \" \" & quoted form of item 2 of argv with prompt \"MagSafe LED wants to install its background service.\" with administrator privileges",
            "-e", "end run",
            script, NSUserName(),
        ]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.terminationHandler = { process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let failed = process.terminationStatus != 0
            Task { @MainActor in
                self.installing = false
                // -128: the user pressed Cancel.
                if failed && !message.contains("-128") { self.error = message }
                self.refresh()
            }
        }
        do { try process.run() } catch {
            installing = false
            self.error = error.localizedDescription
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: LEDModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.installed {
                VStack(alignment: .leading, spacing: 6) {
                    styleButton(.color)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Play a short light melody when finished", isOn: Binding(
                            get: { model.playsMelody }, set: { model.setPlaysMelody($0) }))
                        Toggle("Turn off when Claude is not open", isOn: Binding(
                            get: { model.offWhenClosed }, set: { model.setOffWhenClosed($0) }))
                    }
                    .toggleStyle(.checkbox)
                    .padding(.leading, 20)
                    .padding(.bottom, 6)
                    .disabled(model.style != .color)
                    styleButton(.dark)
                }
                .disabled(model.needsUpdate)
                if model.needsUpdate {
                    Text("A new version of the service is available. macOS will ask for your password.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(model.installing ? "Updating…" : "Update Service") { model.install() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.installing)
                }
                Divider()
                claudeSection
            } else {
                Text("The background service has to be installed once. macOS will ask for your password.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(model.installing ? "Installing…" : "Install") { model.install() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.installing)
            }
            if let error = model.error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            SwitchRow(title: "Show in menu bar", isOn: $model.hidesInMenuBar)
            SwitchRow(title: "Open at login", isOn: Binding(
                get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 320)
    }

    @ViewBuilder
    private var claudeSection: some View {
        if model.claudeConnected {
            HStack {
                Text("Connected to Claude Code")
                Spacer()
                Button("Disconnect") { model.setClaudeConnected(false) }.controlSize(.small)
            }
        } else {
            Text("To show what Claude is doing, the app adds hooks to ~/.claude/settings.json. It saves a copy of the file first.")
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Connect Claude Code") { model.setClaudeConnected(true) }
        }
    }

    /// One radio button. A single picker for both styles would leave no place for the checkboxes between them.
    private func styleButton(_ style: LEDStyle) -> some View {
        Picker("MagSafe LED", selection: Binding<LEDStyle?>(
            get: { model.style == style ? style : nil }, set: { if let new = $0 { model.setStyle(new) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(style.title)
                Text(style.detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tag(LEDStyle?.some(style))
        }
        .pickerStyle(.radioGroup)
        .labelsHidden()
    }
}

struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = LEDModel()
    private var window: NSWindow!
    private var statusItem: NSStatusItem?
    private var closedByWindow = false
    private var subscriptions = Set<AnyCancellable>()

    /// Info.plist has LSUIElement, so there is no Dock icon until the window opens. The app needs it this early:
    /// later, macOS would leave a full screen app for the desktop, but the window would stay behind.
    func applicationWillFinishLaunching(_ notification: Notification) {
        if !startsWithoutWindow() { NSApp.setActivationPolicy(.regular) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if handOverToRunningCopy() { return }
        model.setActive(true)
        NSApp.mainMenu = makeMenu()

        window = NSWindow(contentViewController: NSHostingController(rootView: PanelView(model: model)))
        window.title = "MagSafe LED"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("main")

        // @Published reports the new value before it is stored, so use the values passed in.
        model.$installed.combineLatest(model.$style)
            .sink { [weak self] in self?.updateIcon(installed: $0, style: $1) }
            .store(in: &subscriptions)
        model.$hidesInMenuBar.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyPlacement(inMenuBar: $0) }
            .store(in: &subscriptions)

        applyPlacement(inMenuBar: model.hidesInMenuBar)
        if startsWithoutWindow() { NSApp.setActivationPolicy(.accessory) } else { showWindow() }
    }

    /// Only at login in the menu bar, unless the service needs the user.
    private func startsWithoutWindow() -> Bool {
        model.hidesInMenuBar && startedAtLogin() && model.installed && !model.needsUpdate
    }

    /// macOS marks the "open application" event when it starts a login item. Valid only while the app finishes launching.
    private func startedAtLogin() -> Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    /// macOS allows two copies of the app in different folders to run at once, each with its own bulb.
    /// If another one already runs, shows its window and quits this one.
    private func handOverToRunningCopy() -> Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let url = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                  .first(where: { $0 != .current && !$0.isTerminated })?.bundleURL
        else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in exit(0) }
        return true
    }

    /// The service works on its own, so without a menu bar icon there is no reason to keep running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        closedByWindow = !model.hidesInMenuBar
        return closedByWindow
    }

    /// Quit (button, Cmd-Q, Dock) turns everything off until the app is opened again.
    /// Closing the window does not, and neither does a logout, restart or shutdown.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // macOS gives a reason only when the session ends.
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        if !closedByWindow && reason == nil { model.setActive(false) }
        return .terminateNow
    }

    /// The app was opened again, or its Dock icon was clicked.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }

    /// The Dock icon belongs to the window: it goes away only when the window is closed or the app quits.
    func windowWillClose(_ notification: Notification) {
        if model.hidesInMenuBar { NSApp.setActivationPolicy(.accessory) }
    }

    private func applyPlacement(inMenuBar: Bool) {
        if inMenuBar, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.target = self
            item.button?.action = #selector(showWindow)
            statusItem = item
            updateIcon(installed: model.installed, style: model.style)
        } else if !inMenuBar, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func updateIcon(installed: Bool, style: LEDStyle) {
        let name = installed && style == .dark ? "lightbulb.slash" : "lightbulb"
        statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "MagSafe LED")
    }

    /// Like any Mac app, this one leaves a full screen app for the desktop, and the window opens there.
    @objc private func showWindow() {
        let hadDockIcon = NSApp.activationPolicy() == .regular
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // With a new Dock icon macOS changes the desktop first. A window shown before that would stay behind.
        DispatchQueue.main.asyncAfter(deadline: .now() + (hadDockIcon ? 0 : 0.5)) { [weak self] in
            self?.window.deminiaturize(nil)
            self?.window.makeKeyAndOrderFront(nil)
            // macOS may refuse to activate the app; the window must not stay behind the others.
            self?.window.orderFrontRegardless()
        }
    }

    private func makeMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "Hide MagSafe LED", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit MagSafe LED", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        for menu in [app, window] {
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }
}

@main
struct MagsafeLEDApp {
    @MainActor
    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        // The delegate is a weak reference: keep it alive while the app runs.
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}
