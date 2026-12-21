# MagSafe LED

A small macOS app that controls the MagSafe connector LED and uses it to show what Claude Code is doing.
Personal tool for one Mac: MacBook Air M4 (Mac16,13), macOS 27.3. No Xcode project, no dependencies. Git repository, hosted on GitHub.

## Language

- Talk to the user in **Russian**.
- Everything in the project is **English**: UI, scripts, code comments, docs.

## Behavior (decided by the user, do not change without asking)

| Style | Idle | Claude is working | Claude finished |
|---|---|---|---|
| **Color** | green | orange, steady | green again |
| **Dark** | off | off | plays a light melody of green, orange and off for 10 s, then off |

- Color forces green even while the battery charges. Apple's orange would look the same as "Claude is working".
- Checkbox under Color, "Turn off when Claude is not open" (off by default): the LED is off instead of green while neither the Claude app nor `claude` in a terminal runs. Background processes that Claude Code leaves behind do not count (asked for by the user). A closed window does not count as quitting. A working session is always orange.
- Checkbox under Color, "Play a short light melody when finished" (off by default, asked for by the user): a short melody (`MELODY_SHORT`, 4 flashes, about 2 s; the user found 10 s too long here) plays between orange and green. It plays only when the last working session finishes, not after an interruption. It starts with a pause, because the LED skips a color that follows another one directly.
- Several sessions: Color stays orange while at least one works. Dark plays the melody after each one that finishes.
- Interrupted, failed or closed session: Color returns to green, Dark does not play.
- A new prompt stops the melody. A tool call in another session does not. Switching the style stops it too.
- The melody of Dark is the `MELODY` string in `magsafe-led.c`: 43 characters of 230 ms, about 10 s, `G`, `O` or `.`. The user asked for a fast fairy lights effect in different colors, after trying a slower rhythmic one; the pattern is Claude's choice. The LED can only show green and orange, and it fades by itself. It needs about 215 ms for every change; commands sent during that time are lost, although `magsafe-led status` shows them. Measured on 120 fps videos: at 100 ms about half of the flashes were missing, at 200 ms the delay added up until one was lost. Green to orange without a pause at 200 ms showed only the greens. At 230 ms with pauses all 19 flashes came through. So keep the step above 215 ms and a pause between flashes. `test.sh` reads the pattern from the source. The code and the commands still say "blink".
- There are only these two styles. The old on/off switch and the "no signal", "blink" and "status" styles were removed on purpose.

## App window

- The user asked for an ordinary window instead of a menu bar panel, with a switch to hide in the menu bar. The details below are Claude's choices.
- "Show in menu bar" (called "Hide in menu bar" before; the user read that the wrong way round) off (default): Dock icon, no bulb. Closing the window quits the app; the service keeps working.
- On: a bulb appears in the menu bar. The window stays open until the user closes it (asked for by the user); then the app keeps running, and clicking the bulb opens the same window. The Dock icon is there while the window is open, also when it is minimized, and goes away only when the window is closed or the app quits (asked for by the user). Opening the app always shows the window (asked for by the user). Only a start at login has no window, unless the service has to be installed or updated.
- Opening the app again always shows the window, even if the bulb does not fit in the menu bar.
- Opened over a full screen app, macOS moves to the ordinary desktop and the window opens there, like any Mac app (decided by the user, after trying a window over the full screen app). For this the app gets its Dock icon in `applicationWillFinishLaunching`, and `showWindow` waits 0.5 s when the icon is new; otherwise the window stays behind in full screen. Found by trying on macOS 27.3. `test.sh` does not cover it, so check it over a full screen app after changing it.
- Only one copy runs: a second one from another folder shows the window of the first and quits.
- The Quit button is always in the window, also when "Show in menu bar" is off (asked for by the user).
- Quit (button, Cmd-Q, Dock) turns everything off until the app is opened again, like any Mac app (asked for by the user): macOS controls the LED, hooks do nothing. The root service stays loaded but idle, so that neither quitting nor opening needs a password. Closing the window keeps the LED working, also when that ends the app. So do logout, restart and shutdown (recognized by `kAEQuitReason`), a crash and `pkill`.
- Icon (the user asked for the flat look of the connector in `docs/how-it-works.png`, but with a green glow): dark rounded tile, silver MagSafe connector, glowing green LED. It does not change with the style.
- The setting is `hideInMenuBar` in the `local.magsafe-led.app` defaults.

## Parts

| File | What it is |
|---|---|
| `magsafe-led.c` | One binary: root daemon (`magsafe-led daemon`) and command-line tool |
| `app/MagsafeLED.swift` | Window app (SwiftUI content, AppKit window and menu bar icon): style picker, install/update button, "Show in menu bar", "Open at login" |
| `app/ClaudeHooks.swift` | Adds the hooks to `~/.claude/settings.json` and removes them, for the "Connect Claude Code" button |
| `app/Bridging.h` | Gives Swift access to `notify.h` |
| `app/Info.plist` | App bundle info. `LSUIElement` is on so the Dock icon never flashes at a start without a window; the app shows it together with the window |
| `app/AppIcon.icns` | App icon, a generated file: do not edit by hand |
| `app/make-icon.swift` | Draws the icon. Not part of `install.sh`, see "Working on it" |
| `app/local.magsafe-led.plist` | LaunchDaemon: starts at boot, restarts after a crash |
| `app/install-service.sh` | Root installer, bundled in the app: `install-service.sh <user>` |
| `install.sh` | Builds the app in `build/`, moves it to `/Applications`, opens it. No sudo |
| `test.sh` | Logic tests with a simulated LED, and a test of the app window. No root, does not touch the real service, LED or settings. Eight groups in parallel, about 30 s; one group: `./test.sh color` (or `melody`, `dark`, `sessions`, `system`, `app`, `cli`, `window`). Sleep, wake, cable and macOS changing the LED are simulated with signals and notifications. Not covered: the light itself, clicks on the checkboxes, installing the service, start at login. In `window` a test window and a bulb show up for a few seconds |
| `app/window-test.swift` | Steps of the `window` group. `test.sh` adds it to a copy of `MagsafeLED.swift`; not part of the app |
| `uninstall.sh` | Removes app and service (sudo). Does not remove the Claude Code hooks or the app's defaults |

## How it works

```
Claude Code hook -> magsafe-led claude-start|stop|end -> file in /var/run/magsafe-led + Darwin notification
app              -> state file + Darwin notification
                                  daemon (root) -> SMC key ACLC -> LED
```

- **LED:** SMC key `ACLC`, one byte: 0 = macOS decides, 1 = off, 3 = green, 4 = orange. Anyone can read it, only root can write it. Undocumented by Apple. 1, 3 and 4 were confirmed on this Mac, 0 was not.
- **Daemon:** applies the LED on notifications, power source changes, before sleep and on wake. Every 3 s it checks that macOS has not changed the LED and that working sessions are still alive. On SIGTERM it writes 0. It does not run during sleep.
- **Is Claude open:** the daemon looks at the paths of all processes (`claude_open`): a program named `Claude` or `claude`, or one in `/claude/versions/` (the terminal tool is a link to a file named after its version). The terminal tool counts only with a controlling terminal and a parent that is neither `claude` nor launchd: `claude daemon`, its helpers and background sessions stay for up to hours after the user quits, some with a virtual terminal. Seen with 2.1.353, not documented by Anthropic, so an update can change it. Claude in an editor extension has no terminal and does not count. Only done when the checkbox is on and nothing works; noticed within about 4 s. An npm install of Claude Code runs as `node` and would not be found; this Mac has the native one.
- **Notifications:** `local.magsafe-led.changed`, `.blink`, `.blink-stop`.
- **Sessions:** `/var/run/magsafe-led/<session_id>` exists while a session works. It holds the pid of Claude, so a crashed Claude is noticed. macOS clears the folder at boot. The session id comes from the hook's JSON on stdin.

Installed files:

- `/Applications/MagSafe LED.app`
- `/Library/PrivilegedHelperTools/magsafe-led`, linked from `/usr/local/bin/magsafe-led`
- `/Library/LaunchDaemons/local.magsafe-led.plist`
- `/Library/Application Support/MagsafeLED/state`: `c` (Color) or `d` (Dark), then the checkboxes that are on: `o` (off when Claude is not open), `m` (melody). They are kept while Dark is chosen. A `q` at the end means that the user quit the app: the service writes 0 once and then leaves the LED alone; the app removes the `q` when it opens. The file belongs to the user, so switching needs no password; its folder belongs to root, so write it in place, never atomically. The older format `0 2` is still understood.
- `/var/log/magsafe-led.log`: errors only, normally empty

## Claude Code hooks

In `~/.claude/settings.json`, for all projects. The app adds them with "Connect Claude Code" and removes them with "Disconnect" (asked for by the user, for people who install it from GitHub). Each one runs `/usr/local/bin/magsafe-led claude-<event> >/dev/null 2>&1 || true`.

| Hook | Event |
|---|---|
| `UserPromptSubmit`, `PreToolUse` | `start` |
| `Stop` | `stop` |
| `StopFailure`, `Interrupt`, `SessionEnd` | `end` |

- Keep `|| true`. Exit code 2 from a hook blocks Claude, and the tool returns 2 for commands it does not know (for example when the installed service is older).
- The app never changes the file without a click. It first saves the old one as `settings.json.magsafe-led-backup` (one copy, from before the last change) and does not touch a file it cannot parse. `CLAUDE_CONFIG_DIR` is not supported: an app does not see it.
- `ClaudeHooks.swift` edits the JSON with JavaScriptCore, because `JSONSerialization` loses the order of the keys. The hook commands are there and in `README.md`: change both.
- Only plain calls of `magsafe-led claude-...` are replaced or removed. "Connected" means that all six are there with exactly this command. After changing a command, the button shows "Connect" again and replaces the old ones.
- Disconnecting also deletes the session files, otherwise the LED would stay orange if Claude works at that moment.
- `PreToolUse` is there for turns that continue without a new prompt.

## Working on it

```bash
./test.sh       # only at the end, see below
./install.sh    # rebuild, install and reopen the app
magsafe-led status                 # style and real LED value
magsafe-led style color            # or: dark
magsafe-led blink                  # play the melody
```

- **Do not run tests during development, only at the end** (decided by the user): build and install, let the user try it, and run `./test.sh` once they say the change stays. Keep `test.sh` up to date along the way, and say that the tests have not run yet.
- **`install.sh` does not update the running service.** If `magsafe-led.c` changed, the user has to click "Update Service" in the app window and type the password. Claude cannot do this: there is no passwordless sudo. The app offers the update when its bundled binary differs from the installed one.
- Is the service current?
  ```bash
  cmp /Library/PrivilegedHelperTools/magsafe-led "/Applications/MagSafe LED.app/Contents/Resources/magsafe-led" && echo current
  ```
- To see the real LED over time, run `magsafe-led status` in a loop into a log file. The "finished" state only appears after Claude's answer ends, so start the loop in the background with `nohup` and read the log in the next turn.
- To change the icon, edit `app/make-icon.swift`, then run this and `./install.sh`. If the Dock keeps the old picture, `killall Dock`.
  ```bash
  swift app/make-icon.swift /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o app/AppIcon.icns
  ```
- Computer use did not find this app by name or bundle id. To check window behavior, add steps to `app/window-test.swift` and update the number of checks in `test.sh`. To check how it looks, save the window with `cacheDisplay` into a PNG in a scratch copy of the test. The test app has its own bundle id, settings, state file and notification names, so it does not change the real LED.
- If `test.sh` fails because some text to replace is missing, that text changed in `magsafe-led.c` or `MagsafeLED.swift`: update the replacements in `test.sh`.
- `install.sh` has to wait until the old app is gone: a new one that finds it running would quit.
- macOS `sed` has no `\b`.
- Do not name a C type `Style`: MacTypes.h already has one.

## Not checked yet

- Whether the LED shows the charging state again right after Quit (value 0).
- How the LED behaves with the lid closed and right after a reboot.
- "Open at login" with the window app, in both modes. With "Show in menu bar" off the window is expected to open at every login, with it on only the bulb. The start at login was only simulated (`startedAtLogin`).

## Ideas the user has seen but not asked for

Orange signal when Claude waits for permission, signals only after long tasks, `led-run <command>` for terminal commands, night schedule.
