# MagSafe LED

A small macOS app that controls the MagSafe connector LED and uses it to show what Claude Code is doing.

| Style | Idle | Claude is working | Claude finished |
|---|---|---|---|
| **Color** | green | orange | green again |
| **Dark** | off | off | plays a 10-second light melody in green and orange, then off |

With Color, the LED can also play a 2-second melody before it turns green again, and turn off while Claude is not open.

While the app controls the LED, it no longer shows the charging state: Color stays green even while the battery charges.

Closing the window keeps the LED working. Quit gives the LED back to macOS until you open the app again; the background service stays installed but does nothing.

> **Note:** This is a personal tool, tested on one Mac only: MacBook Air M4 with macOS 27.3.
> It writes to an SMC key (`ACLC`) that Apple does not document, and its service runs as root. Use at your own risk.

## How it works

![Claude Code hooks call a small CLI, which tells a root service to set the MagSafe LED. With two sessions at once, Color mode stays orange until the last one is done, and Dark mode flashes green and orange after each one finishes.](docs/how-it-works.png)

## What it does on your Mac

There are no prebuilt downloads: you build everything from the source in this repository.

- **No network.** The app and the service contain no networking code. No telemetry, no updates.
- **Why root?** Only root can write to the SMC. The service writes one key, `ACLC` (the LED), and no others. The app window and the Claude Code hooks run as your normal user.
- **Password dialog.** The app never sees your password. It runs [`app/install-service.sh`](app/install-service.sh) through the standard macOS administrator dialog (`osascript`).
- **Claude Code hooks.** Claude Code passes each hook a JSON text that can include your prompt or tool input. The tool takes only `session_id` from it. It does not store or log anything else.
- **Process list.** With "Turn off when Claude is not open" on, the service checks the paths of running processes to see whether Claude is one of them. The list is not stored.
- **Claude settings.** The app changes `~/.claude/settings.json` only when you click "Connect Claude Code" or "Disconnect". It adds or removes its own hooks, leaves your other settings alone, and first saves a copy as `settings.json.magsafe-led-backup` in the same folder. The copy is from before the last change.

Installed files:

| Path | What it is |
|---|---|
| `/Applications/MagSafe LED.app` | The app |
| `/Library/PrivilegedHelperTools/magsafe-led` | The service and command-line tool |
| `/usr/local/bin/magsafe-led` | Link to the tool |
| `/Library/LaunchDaemons/local.magsafe-led.plist` | Starts the service at boot |
| `/Library/Application Support/MagsafeLED/state` | The chosen style |
| `/var/run/magsafe-led/` | One small file per working session, cleared at boot |
| `/var/log/magsafe-led.log` | Errors only |
| `~/.claude/settings.json.magsafe-led-backup` | Copy of your Claude Code settings, only after you connect or disconnect |

## Requirements

- Mac with Apple silicon and a MagSafe port
- Xcode Command Line Tools (`xcode-select --install`)

## Install

```bash
git clone https://github.com/northcompile/magsafe-led.git
cd magsafe-led
./install.sh
```

This builds the app, moves it to `/Applications` and opens it. Then, in the app window:

1. Click "Install" to install the background service. macOS asks for your password.
2. Click "Connect Claude Code" to let the LED show what Claude is doing.
3. Choose Color or Dark.

## Connect Claude Code

"Connect Claude Code" in the app window adds the hooks to `~/.claude/settings.json`, next to any hooks you already have. "Disconnect" removes only the hooks of this app. The file is written with an indent of two spaces, and a file that is not valid JSON is left alone. If a Claude Code session that is already open does not change the LED, restart it.

Skip this step if you only want to turn the LED off: choose Dark.

<details>
<summary>Add the hooks by hand</summary>

If you use another settings folder (`CLAUDE_CONFIG_DIR`), add these hooks to `settings.json` there. If the file already has a `hooks` section, merge them into it.

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-start >/dev/null 2>&1 || true" }] }],
    "PreToolUse": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-start >/dev/null 2>&1 || true" }] }],
    "Stop": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-stop >/dev/null 2>&1 || true" }] }],
    "StopFailure": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-end >/dev/null 2>&1 || true" }] }],
    "Interrupt": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-end >/dev/null 2>&1 || true" }] }],
    "SessionEnd": [{ "hooks": [{ "type": "command", "command": "/usr/local/bin/magsafe-led claude-end >/dev/null 2>&1 || true" }] }]
  }
}
```

</details>

## Command line

```bash
magsafe-led status        # style and real LED value
magsafe-led style color   # or: dark
magsafe-led blink         # play the light melody
```

## Uninstall

First click "Disconnect" in the app, and turn off "Open at login" if you use it. Then run:

```bash
./uninstall.sh
```

The script removes the app and the service, and asks macOS to control the LED again. If the LED does not go back to normal, restart the Mac.

If you did not click "Disconnect", remove the hooks from `~/.claude/settings.json` yourself. The script also leaves the copy of your Claude Code settings, `~/.claude/settings.json.magsafe-led-backup`. The app's own preferences can be removed with `defaults delete local.magsafe-led.app`.

## Development

Run `./test.sh` after any change. It uses a simulated LED and needs no root. A test window shows up for a few seconds. See [CLAUDE.md](CLAUDE.md) for how everything works.

## License

[MIT](LICENSE)
