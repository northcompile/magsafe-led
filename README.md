# MagSafe LED

A small macOS app that controls the MagSafe connector LED and uses it to show what Claude Code is doing.

| Style | Idle | Claude is working | Claude finished |
|---|---|---|---|
| **Color** | green | orange | green again |
| **Dark** | off | off | plays a 10-second light melody in green and orange, then off |

With Color, the LED can also play a 2-second melody before it turns green again, and turn off while Claude is not open.

While the service runs, the LED no longer shows the charging state: Color stays green even while the battery charges.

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
- **Claude settings.** The app does not touch `~/.claude/settings.json`. You add the hooks yourself.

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

## Requirements

- Mac with Apple silicon and a MagSafe port
- Xcode Command Line Tools (`xcode-select --install`)

## Install

```bash
./install.sh
```

This builds the app, moves it to `/Applications` and opens it. Click the install button in the window to install the background service. macOS asks for your password.

## Connect Claude Code

Add these hooks to `~/.claude/settings.json`. If the file already has a `hooks` section, merge them into it.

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

## Command line

```bash
magsafe-led status        # style and real LED value
magsafe-led style color   # or: dark
magsafe-led blink         # play the light melody
```

## Uninstall

```bash
./uninstall.sh
```

Turn off "Open at login" in the app first if you use it. The script removes the app and the service, and asks macOS to control the LED again. If the LED does not go back to normal, restart the Mac.

Remove the hooks from `~/.claude/settings.json` yourself. The app's own preferences can be removed with `defaults delete local.magsafe-led.app`.

## Development

Run `./test.sh` after any change. It uses a simulated LED and needs no root. A test window shows up for a few seconds. See [CLAUDE.md](CLAUDE.md) for how everything works.

## License

[MIT](LICENSE)
