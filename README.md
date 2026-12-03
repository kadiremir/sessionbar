# claude-macos-menubar

Unofficial macOS menu-bar companion for Claude Code sessions in the Claude desktop app.
Not affiliated with Anthropic.

The Claude app's sidebar groups sessions by project folder, which makes it hard to find
the chat you started a few minutes ago. This puts your **10 most recent sessions, across
all folders**, one click away in the menu bar, with their status.

```
[✳] 🟢1 🟡1 🔵2                ← orange badge + counts: working, needs you, done but unread
─────────────────────────────────────────────
🟢  Fix flaky test            my-repo · now   ⌘1
🔵  Review MR findings        infracode · 5m  ⌘2
⚪️  GIF upload to device      tab5 · 17h      ⌘3
…
```

- Click a row (or press its number) to jump to that session in the Claude app.
- Status: 🟢 working · 🟡 needs you · 🔵 done, unread · ⚪️ idle
- Refreshes every 5 seconds and whenever you open the menu.

## Install

Requires macOS 13+ and the Xcode command-line tools (`xcode-select --install`).

```sh
./build.sh --install
```

This builds the app, copies it to `~/Applications/Claude Menubar.app` and launches it.
To start it at login: System Settings → General → Login Items → add *Claude Menubar*.

## How it works

It reads, never writes, the session records the Claude desktop app keeps in
`~/Library/Application Support/Claude/claude-code-sessions/`, and opens a session with
its `claude://claude.ai/epitaxy/<session-id>` deep link.

Both are internal details of the Claude app, not a public API, so an app update can
break this tool. Status is inferred from timestamps in those records, so it is
approximate: a session waiting on a permission prompt may show as working.

Debug: print what the menu would show.

```sh
"build/Claude Menubar.app/Contents/MacOS/claude-macos-menubar" --print
```

## Ideas

Notifications when a session finishes or needs you · search · pinned sessions ·
new session in a chosen folder · usage and cost · global hotkey.
