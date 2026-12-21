
// Not part of the app: test.sh adds this to a copy of MagsafeLED.swift, because it needs the private members.
extension AppDelegate {
    private func check(_ name: String, window visible: Bool, menuBar: Bool) {
        let ok = window.isVisible == visible && (statusItem != nil) == menuBar
            && (NSApp.activationPolicy() == .accessory) == menuBar
        print(ok ? "ok   " : "FAIL ", "window: \(name)")
    }

    private func check(_ name: String, stateFile expected: String) {
        let found = (try? String(contentsOfFile: statePath, encoding: .utf8)) ?? "nothing"
        print(found == expected + "\n" ? "ok   " : "FAIL ", "settings: \(name)")
    }

    private func testSettings() async {
        model.setStyle(.color)
        model.setPlaysMelody(true)
        check("melody on", stateFile: "cm")
        model.setOffWhenClosed(true)
        check("both options on", stateFile: "com")
        model.setStyle(.dark)
        check("options are kept in Dark", stateFile: "dom")
        model.setPlaysMelody(false)
        check("melody off again", stateFile: "do")
        // As the command-line tool does.
        try? "cm\n".write(toFile: statePath, atomically: false, encoding: .utf8)
        notify_post(changedNotification)
        try? await Task.sleep(for: .seconds(0.5))
        let ok = model.style == .color && model.playsMelody && !model.offWhenClosed
        print(ok ? "ok   " : "FAIL ", "settings: follows changes from outside")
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
            await testSettings()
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
