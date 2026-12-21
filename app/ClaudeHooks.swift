import Foundation
import JavaScriptCore

/// Adds the Claude Code hooks to its settings file and removes them again. Everything else in the file stays as it is.
struct ClaudeHooks {
    let path: String

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// JavaScript, because JSON.parse and JSON.stringify keep the order of the keys. JSONSerialization does not.
    private static let script = #"""
    (function (text, action) {
        const command = event => `/usr/local/bin/magsafe-led claude-${event} >/dev/null 2>&1 || true`;
        const events = {
            UserPromptSubmit: "start", PreToolUse: "start", Stop: "stop",
            StopFailure: "end", Interrupt: "end", SessionEnd: "end",
        };
        // Only plain calls of the tool. A longer command that also calls it belongs to the user.
        const ours = /^(\S*\/)?magsafe-led claude-(start|stop|end)(\s*>\s*\/dev\/null 2>&1)?(\s*\|\|\s*true)?$/;
        const isObject = value => value !== null && typeof value === "object" && !Array.isArray(value);
        const entries = group => isObject(group) && Array.isArray(group.hooks) ? group.hooks : [];
        const isOurs = hook => isObject(hook) && typeof hook.command === "string" && ours.test(hook.command.trim());

        const settings = text.trim() === "" ? {} : JSON.parse(text);
        if (!isObject(settings)) throw new Error("the file is not a JSON object");
        if (settings.hooks !== undefined && !isObject(settings.hooks)) throw new Error("\"hooks\" is not an object");
        const hooks = settings.hooks ?? {};
        for (const name in hooks)
            if (!Array.isArray(hooks[name])) throw new Error(`"hooks.${name}" is not a list`);

        const isConnected = name => (hooks[name] ?? []).some(group =>
            [undefined, "", "*"].includes(group?.matcher)
            && entries(group).some(hook => hook?.type === "command" && hook.command === command(events[name])));
        const remove = name => {
            hooks[name] = hooks[name].filter(group => {
                const kept = entries(group).filter(hook => !isOurs(hook));
                if (kept.length === entries(group).length) return true;
                group.hooks = kept;
                return kept.length > 0;
            });
        };

        const names = Object.keys(events);
        if (action === "status") return names.every(isConnected);
        if (action === "connect") {
            for (const name of names.filter(name => !isConnected(name))) {
                if (hooks[name]) remove(name); else hooks[name] = [];
                hooks[name].push({ hooks: [{ type: "command", command: command(events[name]), timeout: 5 }] });
            }
            settings.hooks = hooks;
        } else {
            for (const name of Object.keys(hooks)) {
                const before = hooks[name].length;
                remove(name);
                if (before > 0 && hooks[name].length === 0) delete hooks[name];
            }
            if (Object.keys(hooks).length === 0) delete settings.hooks;
        }
        return JSON.stringify(settings, null, 2) + "\n";
    })
    """#

    private func run(_ action: String, on text: String) throws -> JSValue {
        guard let context = JSContext(),
              let result = context.evaluateScript(Self.script)?.call(withArguments: [text, action])
        else { throw Failure(errorDescription: "JavaScript is not available") }
        if let exception = context.exception { throw Failure(errorDescription: exception.toString()) }
        return result
    }

    /// A missing file is the same as an empty one, a file that cannot be read is an error.
    private func read() throws -> String {
        FileManager.default.fileExists(atPath: path) ? try String(contentsOfFile: path, encoding: .utf8) : ""
    }

    /// True only if all hooks are there.
    var isConnected: Bool {
        (try? run("status", on: read()).toBool()) ?? false
    }

    /// Saves a copy of the file next to it before the change.
    func setConnected(_ on: Bool) throws {
        let files = FileManager.default
        let old = try read()
        guard let new = try run(on ? "connect" : "disconnect", on: old).toString() else { return }
        // The file can be a link into a folder with dotfiles: change the real file, keep the link.
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard files.fileExists(atPath: file.path) else {
            guard on else { return }
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(new.utf8).write(to: file, options: .atomic)
            return
        }
        let backup = URL(fileURLWithPath: path + ".magsafe-led-backup")
        if files.fileExists(atPath: backup.path) { try files.removeItem(at: backup) }
        try files.copyItem(at: file, to: backup)
        // Settings can hold secrets, so the access rights have to stay the same.
        let permissions = try files.attributesOfItem(atPath: file.path)[.posixPermissions]
        try Data(new.utf8).write(to: file, options: .atomic)
        if let permissions { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path) }
    }
}
