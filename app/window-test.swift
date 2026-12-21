
// Not part of the app: test.sh adds this to a copy of MagsafeLED.swift, because it needs the private members.
extension AppDelegate {
    private func check(_ name: String, window visible: Bool, menuBar: Bool) {
        let ok = window.isVisible == visible && (statusItem != nil) == menuBar
            // The Dock icon is there exactly while the window is open.
            && (NSApp.activationPolicy() == .regular) == visible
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

    private func check(_ name: String, _ ok: Bool) { print(ok ? "ok   " : "FAIL ", "hooks: \(name)") }

    private func testHooks() {
        let files = FileManager.default
        let backup = claudeSettingsPath + ".magsafe-led-backup"
        func content(_ path: String = claudeSettingsPath) -> String {
            (try? String(contentsOfFile: path, encoding: .utf8)) ?? "nothing"
        }
        func write(_ text: String) { try! text.write(toFile: claudeSettingsPath, atomically: false, encoding: .utf8) }

        model.setClaudeConnected(true)
        check("creates a missing file", model.claudeConnected && model.error == nil)
        model.setClaudeConnected(false)
        check("disconnect leaves nothing behind", !model.claudeConnected && content() == "{}\n")

        // Order of the keys, other hooks and access rights have to survive.
        let original = """
        {
          "theme": "auto",
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "say done; /usr/local/bin/magsafe-led claude-stop"
                  }
                ]
              }
            ],
            "Notification": []
          },
          "env": {
            "B": "a/b",
            "A": "é"
          }
        }

        """
        write(original)
        try! files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: claudeSettingsPath)
        model.setClaudeConnected(true)
        let connected = content()
        check("connects next to other hooks", model.claudeConnected && connected.contains("say done"))
        check("saves a copy first", content(backup) == original)
        let rights = try? files.attributesOfItem(atPath: claudeSettingsPath)[.posixPermissions] as? Int
        check("keeps the access rights", rights == 0o600)
        model.setClaudeConnected(true)
        check("connecting twice adds nothing", content() == connected)

        try! "1".write(toFile: sessionsPath + "/test-session", atomically: false, encoding: .utf8)
        model.setClaudeConnected(false)
        check("disconnect restores the file and forgets sessions",
              content() == original && !files.fileExists(atPath: sessionsPath + "/test-session"))

        // The user changes a setting while connected: the old copy must not come back.
        model.setClaudeConnected(true)
        write(content().replacingOccurrences(of: "\"auto\"", with: "\"dark\""))
        model.setClaudeConnected(false)
        check("disconnect keeps settings changed after connecting",
              content() == original.replacingOccurrences(of: "\"auto\"", with: "\"dark\""))

        // Another hook in the same group as ours, before and after it.
        func group(_ commands: [String]) -> String {
            let hooks = commands.map { """
                      {
                        "type": "command",
                        "command": "\($0)"
                      }
            """ }.joined(separator: ",\n")
            return """
            {
              "hooks": {
                "Stop": [
                  {
                    "hooks": [
            \(hooks)
                    ]
                  }
                ]
              }
            }

            """
        }
        let ours = "/usr/local/bin/magsafe-led claude-stop >/dev/null 2>&1 || true"
        write(group(["say before", ours, "say after"]))
        model.setClaudeConnected(true)
        let sharedConnected = model.claudeConnected
            && content().components(separatedBy: "claude-stop").count == 2
        model.setClaudeConnected(false)
        check("shared group: adds no second hook, removes only ours",
              sharedConnected && content() == group(["say before", "say after"]))

        write("{ broken")
        model.setClaudeConnected(true)
        check("does not touch a broken file", content() == "{ broken" && model.error != nil && !model.claudeConnected)
        write("{}")
        model.setClaudeConnected(false)
    }

    func runWindowTest() {
        setvbuf(stdout, nil, _IONBF, 0)
        Task { @MainActor in
            func pause() async { try? await Task.sleep(for: .seconds(0.7)) }
            await pause()
            if CommandLine.arguments[1] == "start-in-menu-bar" {
                check("opened by the user in the menu bar", window: true, menuBar: true)
                check("opening the app turns the LED control on", stateFile: "cm")
                NSApp.terminate(nil)
                return
            }
            if CommandLine.arguments[1] == "logout" {
                // What macOS sends to every app when the user logs out.
                let event = NSAppleEventDescriptor(
                    eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                    targetDescriptor: .init(processIdentifier: getpid()),
                    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                event.setAttribute(.init(enumCode: OSType(kAELogOut)), forKeyword: AEKeyword(kAEQuitReason))
                _ = try? event.sendEvent(options: .noReply, timeout: 1)
                await pause()
                exit(1)
            }
            check("opens as an ordinary app", window: true, menuBar: false)
            await testSettings()
            testHooks()
            model.hidesInMenuBar = true
            await pause()
            check("stays open with its Dock icon when shown in the menu bar", window: true, menuBar: true)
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
