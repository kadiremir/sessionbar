# Sessionbar

Unofficial macOS menu-bar companion for Claude Code sessions in the Claude desktop app,
and for chats and coding sessions in the ChatGPT desktop app. Not affiliated with Anthropic or OpenAI.

The Claude app's sidebar groups sessions by project folder, which makes it hard to find
the chat you started a few minutes ago. This puts your **10 most recent sessions, across
all folders and both apps**, one click away in the menu bar, with their status.

Click the menu bar icon to open a panel:

- **Waiting on you** — sessions that stopped on a question sit on top as a card, with the
  question and an *Answer* button.
- **Working** and **Recent** — each row shows the icon of the app it belongs to (Claude or
  ChatGPT), title, folder, git branch and model. A spinning ring means working, a blue badge means finished but not opened yet.
- **Filters** — *All*, *Active* (working or waiting on you) and *Unread*.
- **Keyboard** — `↑` `↓` and `↵`, `⌘1`–`⌘9` to jump, or just type to search. `esc` closes.
- **Hover a row** to show its folder in Finder or copy its link.
- **Menu bar dot** — amber when a session waits on you, pulsing green while one is
  working, blue for unread.

It refreshes every 5 seconds and whenever you open it. Launch at login and Quit are under
the gear button.

## Install

Requires macOS 13+ and the Xcode command-line tools (`xcode-select --install`).

```sh
./build.sh --install
```

This builds the app, copies it to `~/Applications/Sessionbar.app` and launches it.

### Usage limits (optional)

The panel can show how much of your 5-hour and weekly limits is left. Claude Code only
hands those figures to a status line script, so point it at the one in this repo by adding
this to `~/.claude/settings.json` (use the real path):

```json
"statusLine": { "type": "command", "command": "/path/to/sessionbar/Scripts/statusline-usage.sh" }
```

The figures update while a Claude Code session is running and are dimmed when older than
15 minutes. Without the script the row is simply hidden.

## How it works

Nothing is written to either app's data.

**Claude** — session records in
`~/Library/Application Support/Claude/claude-code-sessions/`, opened with
`claude://claude.ai/epitaxy/<session-id>`. Status is inferred from timestamps in those
records, so it is approximate: a session waiting on a permission prompt may show as working.

**ChatGPT** — coding threads from the thread list in `~/.codex/state_<n>.sqlite` (title,
folder, branch, model, read state) and ordinary chats from the conversation catalog in
`~/.codex/sqlite/codex.db`, both opened with `codex://threads/<thread-id>`. A coding
thread counts as working when its session log ends inside a task, a chat while the app
lists it among its active turns. Sub-agent threads are left out, and so are the copies
ChatGPT imports from Claude Code, unless you carried one on in ChatGPT. There is no
"waiting on you" signal for ChatGPT, and chats have no unread state.

App icons are taken from the installed apps at run time; none are bundled.

All of this relies on internal details of both apps, not public APIs, so an app update can
break it.

Debug: print the session list, or render the panel to a PNG without showing it.

```sh
"build/Sessionbar.app/Contents/MacOS/sessionbar" --print --chatgpt
"build/Sessionbar.app/Contents/MacOS/sessionbar" --snapshot panel.png --sample-usage
```

## Ideas

Notifications when a session finishes or needs you · pinned sessions ·
new session in a chosen folder · global hotkey.
