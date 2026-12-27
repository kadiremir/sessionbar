<h1 align="center">Sessionbar</h1>

<p align="center">
  <b>All your Claude and ChatGPT sessions, one click away in the macOS menu bar.</b><br>
  <sub>Who is working? Who is waiting for you? How much of your limits is left?</sub>
</p>

<p align="center">
  <img src="docs/panel-dark.png" width="340" alt="Sessionbar panel in dark appearance">
  <img src="docs/panel-light.png" width="340" alt="Sessionbar panel in light appearance">
</p>

<p align="center"><sub>Screenshots use made-up sample data. Your sessions stay on your Mac.</sub></p>

---

## Why?

You start a chat in Claude, another in ChatGPT, a third in some other project folder…
and ten minutes later you are hunting through two sidebars for the one that just
finished. Sessionbar puts your **10 most recent sessions from both apps** in one small
panel, newest first, with their status. Click one and you are back in it.

## What you get

| | |
|---|---|
| 🟠 **Waiting on you** | Sessions that stopped on a question float to the top as a card, with the question and an *Answer* button. |
| 🟢 **Working** | A spinning ring around the app icon while a session is busy. |
| 🔵 **Unread** | A blue badge on sessions that finished while you were elsewhere. |
| ☕ **Keep awake** | Switch on the cup and the display stays awake for as long as any session is working. |
| 🔔 **Tell me when it's done** | Switch on the bell for a popup and a sound whenever a session finishes or needs you. |
| 📊 **Usage limits** | How much of your 5-hour and weekly limits is left, one row per app, read live. |
| 🔎 **Search and filters** | Just start typing. Or filter by *All*, *Active*, *Unread*. |
| ⌨️ **Keyboard first** | `↑` `↓` `↵` to move and open, `⌘1`–`⌘9` to jump, `esc` to close. |
| 🌗 **Dark or light** | A sun/moon button switches appearance, or follow the system. |
| 🎛️ **One app only?** | Switch Claude or ChatGPT off entirely in the gear menu. |

The menu bar icon itself carries a small dot: **amber** when something waits on you,
**pulsing green** while something is working, **blue** for unread.

Hover a row to show its folder in Finder or copy its link. Launch at login and Quit live
under the gear button.

## Get started

You need macOS 13 or later and the Xcode command-line tools (not full Xcode):

```sh
xcode-select --install
```

Then:

```sh
git clone https://github.com/kadiremir/sessionbar.git
cd sessionbar
./build.sh --install
```

That builds the app, copies it to `~/Applications/Sessionbar.app` and starts it. Look for
the little spark in your menu bar.

## What each feature needs

Everything is optional. A feature whose requirement is missing is simply hidden.

| Feature | Needs |
|---|---|
| Claude sessions | The Claude desktop app, with at least one Claude Code session started in it. |
| ChatGPT chats and coding sessions | The ChatGPT desktop app in `/Applications`, signed in. |
| Opening a session by clicking it | The app it belongs to. |
| ChatGPT usage limits | The ChatGPT desktop app, signed in. Nothing else. |
| Claude usage limits | The Claude desktop app, signed in — read automatically, with one Keychain "Allow" the first time. A Sign in button is the fallback (next section). |
| Git branch on a row | `git`, which comes with the command-line tools. Folders under Desktop, Documents and Downloads are skipped to avoid macOS permission prompts. |
| Launch at login | Sessionbar installed in `~/Applications` or `/Applications`. |

### Claude usage limits

With the Claude desktop app signed in, there is **nothing to do**. Sessionbar reads the
limits automatically: the app seals its own login in its config, and macOS holds the key
that unseals it. The first time Sessionbar reaches for that key, macOS shows one Keychain
dialog — click **Always Allow** and it never asks again. Sessionbar never sees, stores or
sends the login; it only unseals it in memory to ask for the figures, the same way the
Claude app itself does. Everything it reads is read-only.

If that Keychain dialog keeps rejecting your Mac password, your "login" keychain is out of
sync with your account password (it happens after a password change). Fix it in **Keychain
Access → Edit → Change Password for Keychain "login"**, or use the fallback below.

**Fallback — a one-time sign-in.** If the automatic read is unavailable (no desktop app,
or you declined the Keychain dialog), the Claude row shows a **Sign in** button. It starts
the bundled Claude Code tool's own sign-in, which opens your browser; approve it and the
row fills in. In Terminal the same thing is:

```sh
"$(ls -d ~/Library/Application\ Support/Claude/claude-code/*/*/claude.app/Contents/MacOS/claude | tail -1)" auth login
```

If you already have the `claude` command installed, `claude auth login` works too.

When neither is set up, the Claude row tells you so and offers the button:

<p><img src="docs/panel-signed-out.png" width="340" alt="Sessionbar with the Claude sign-in hint"></p>

> **Good to know:** this login lasts about 8 hours. When it runs out, Sessionbar has
> Claude Code renew it by sending one tiny request (a one-word reply from the smallest
> model, nothing saved); if that does not work, the row shows "Sign-in expired" with
> the Sign in button, rather than old numbers.

## Usage limits, in detail

The percentages are what is **left**, the same way both apps show them. Figures are
fetched every 5 minutes, every 2 minutes while the panel is open, and when you open it.
Hover a meter for its reset time. Sessionbar never shows numbers it cannot stand behind:
if a lookup keeps failing for 5 minutes, the row shows a short hint instead. Claude's
service refuses when asked too often; Sessionbar then waits as long as the service says and
shows the last figures dimmed, for at most 15 minutes.

- **ChatGPT** — Sessionbar asks the Codex tool that ships inside the ChatGPT app
  (`codex app-server`, one `account/rateLimits/read` request). The tool uses the login it
  already has; Sessionbar never sees its credentials.
- **Claude** — Sessionbar reads Claude Code's login from the macOS Keychain (through the
  system `security` tool, as Claude Code does) and asks the service behind Claude Code's
  `/usage` screen. The token is used for that one request and is never stored, logged or
  refreshed. This is not a public API and may stop working one day. If you would rather
  not have it, switch Claude off in the gear menu, or skip the sign-in above.

## Deleted and archived sessions

Delete or archive a session in Claude or ChatGPT and it leaves Sessionbar at the next
refresh, within 5 seconds. A ChatGPT chat deleted on another device disappears once the
ChatGPT app on this Mac has synced.

## Keep awake and "tell me when it's done"

Two switches sit beside the filters. They cover every session and stay on until you
switch them off; a switch that is on turns indigo and shows its name.

- **Cup** — holds the display awake through macOS's own power setting (the one
  `caffeinate -d` uses) for as long as any session is working. Sessionbar must be running.
- **Bell** — whenever a Claude session, a ChatGPT coding session or an ordinary ChatGPT
  chat finishes, a small popup appears under the menu bar with a sound. Click it to jump
  to the session. It says *Finished* or *Waiting on you*.

## Is it safe?

- **Read-only.** Sessionbar never writes to either app's data.
- **Local.** Session titles, folders and questions never leave your Mac. The only network
  request Sessionbar makes itself is the Claude usage lookup described above.
- **Unofficial.** Not affiliated with Anthropic or OpenAI. It relies on internal details
  of both apps, so an app update can break a feature; when that happens the feature hides
  itself instead of showing wrong data.

## How it works

**Claude** — session records in
`~/Library/Application Support/Claude/claude-code-sessions/`, opened with
`claude://claude.ai/epitaxy/<session-id>`. Status is inferred from timestamps in those
records, so it is approximate: a session waiting on a permission prompt may show as
working.

**ChatGPT** — coding threads from the thread list in `~/.codex/state_<n>.sqlite` (title,
folder, branch, model, read state) and ordinary chats from the conversation catalog in
`~/.codex/sqlite/codex.db`, both opened with `codex://threads/<thread-id>`. A coding
thread counts as working when its session log ends inside a task. Ordinary chats never
show as working, so the cup does not cover them: the app keeps no local record of a
reply being written. It does stamp the chat as updated when the reply has finished, and
the bell announces that. The end of a coding turn comes from
`~/.codex/thread_history_<n>.sqlite`. Sub-agent threads are left out, and so are the copies
ChatGPT imports from Claude Code, unless you carried one on in ChatGPT. There is no
"waiting on you" signal for ChatGPT, and chats have no unread state.

App icons are taken from the installed apps at run time; none are bundled. The list
refreshes every 5 seconds and whenever you open the panel.

## Troubleshooting and development

```sh
build/Sessionbar.app/Contents/MacOS/sessionbar --print
```

prints the sessions and usage figures Sessionbar reads. When Claude's limits cannot be
read it says why: no login in the Keychain, login expired, or service unreachable.

```sh
Scripts/test.sh
```

builds the app, runs the self-test (limit calculations, deleted sessions, the switches),
reads the live figures twice to check they are stable, and plays a sound when everything
passes. `--demo-popup` shows the "finished" popup with a made-up session.

```sh
Scripts/update-screenshots.sh
```

re-renders the screenshots above from the sample data in `Sources/Sample.swift`. To
render the panel to a PNG without showing it:

```sh
build/Sessionbar.app/Contents/MacOS/sessionbar --snapshot panel.png --sample
```

Notes for coding agents are in [AGENTS.md](AGENTS.md).

## Ideas

Notifications when a session finishes or needs you · pinned sessions ·
new session in a chosen folder · global hotkey.
