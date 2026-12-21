
// Not part of the app: test.sh adds this to a copy of MagsafeLED.swift, because it needs the private members.
extension AppDelegate {
    private func check(_ name: String, window visible: Bool, menuBar: Bool) {
        let ok = window.isVisible == visible && (statusItem != nil) == menuBar
            && (NSApp.activationPolicy() == .accessory) == menuBar
        print(ok ? "ok   " : "FAIL ", "window: \(name)")
    }

    func runWindowTest() {
        setvbuf(stdout, nil, _IONBF, 0)
        Task { @MainActor in
            func pause() async { try? await Task.sleep(for: .seconds(0.7)) }
            await pause()
            if CommandLine.arguments[1] == "start-in-menu-bar" {
                check("opened by the user in the menu bar", window: true, menuBar: true)
                exit(0)
            }
            check("opens as an ordinary app", window: true, menuBar: false)
            model.hidesInMenuBar = true
            await pause()
            check("stays open when hidden in the menu bar", window: true, menuBar: true)
            window.performClose(nil)
            await pause()
            check("closed by the user, app keeps running", window: false, menuBar: true)
            statusItem?.button?.performClick(nil)
            await pause()
            check("opens from the menu bar", window: true, menuBar: true)

            window.performClose(nil)
            let copy = Process()
            copy.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
            try! copy.run()
            for _ in 0..<50 where copy.isRunning { try? await Task.sleep(for: .seconds(0.1)) }
            print(copy.isRunning ? "FAIL " : "ok   ", "window: second copy quits")
            if copy.isRunning { copy.terminate() }
            await pause()
            check("second copy shows the window of the first", window: true, menuBar: true)

            model.hidesInMenuBar = false
            await pause()
            check("back to an ordinary app", window: true, menuBar: false)
            window.performClose(nil)
            await pause()
            print("FAIL  window: closing it does not quit the app")
            exit(1)
        }
    }
}
