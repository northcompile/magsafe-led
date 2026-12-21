# MagSafe LED

A small macOS app that controls the MagSafe connector LED and uses it to show what Claude Code is doing.

| Style | Idle | Claude is working | Claude finished |
|---|---|---|---|
| **Color** | green | orange | green again |
| **Dark** | off | off | blinks green for 10 seconds, then off |

With Color, the LED can also turn off while Claude is not open.

> **Note:** This is a personal tool, tested on one Mac only: MacBook Air M4 with macOS 27.3.
> It writes to an SMC key (`ACLC`) that Apple does not document, and its service runs as root. Use at your own risk.

## Requirements

- Mac with Apple silicon and a MagSafe port
- Xcode Command Line Tools (`xcode-select --install`)

## Install

```bash
./install.sh
```

This builds the app, copies it to `/Applications` and opens it. Click the install button in the window to install the background service. macOS asks for your password.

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
magsafe-led blink         # test the blinking
```

## Uninstall

```bash
./uninstall.sh
```

This removes the app and the service. Remove the hooks from `~/.claude/settings.json` yourself.

## Development

Run `./test.sh` after any change to `magsafe-led.c`. It uses a simulated LED and needs no root. See [CLAUDE.md](CLAUDE.md) for how everything works.
