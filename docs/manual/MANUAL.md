# MyComputerAgent (mca) User Manual

**English** | [日本語](MANUAL.ja.md) | [한국어](MANUAL.ko.md) | [README](../../README.md)

## Table of contents

1. [What it is](#1-what-it-is)
2. [Install and build](#2-install-and-build)
3. [Permissions](#3-permissions)
4. [First run](#4-first-run)
5. [Talk to It](#5-talk-to-it)
6. [Meeting assistant](#6-meeting-assistant)
7. [API keys](#7-api-keys)
8. [Command line (mca)](#8-command-line-mca)
9. [Using it from Claude Code and Codex (MCP)](#9-using-it-from-claude-code-and-codex-mcp)
10. [The menu bar item and the panel](#10-the-menu-bar-item-and-the-panel)
11. [The chat window](#11-the-chat-window)
12. [Watching your screen and the screen picker](#12-watching-your-screen-and-the-screen-picker)
13. [Voice, language and speech settings](#13-voice-language-and-speech-settings)
14. [Keyboard shortcuts](#14-keyboard-shortcuts)
15. [Privacy model](#15-privacy-model)
16. [Where your data lives and how to delete it](#16-where-your-data-lives-and-how-to-delete-it)
17. [Troubleshooting](#17-troubleshooting)
18. [FAQ](#18-faq)

---

## 1. What it is

MyComputerAgent (command name `mca`) does two things. You tell it what you want, by voice or in writing, and it does it on your Mac: it looks at the screen, moves the mouse and types. And it sits in on your meetings: it suggests what to say when you are asked something, explains the technical terms and writes the notes.

It can do more, on request: a chat about what is on your screen, a watch that speaks up when it notices a mistake, a searchable history on your own Mac, and tools for other agents over MCP.

It lives in the menu bar (a sparkle icon) and has no Dock icon.

**Requirements**

- macOS 26 or later on an Apple Silicon Mac.
- To build from source: Xcode 26.6 or later (Swift 6.2 or later).
- A Gemini API key with billing turned on (see [API keys](#7-api-keys)). Without one, the two main features run on an OpenAI key, or, with less, on an Anthropic one. Without any key, recording, local search and local GUI grounding still work.

This manual describes what the app does today. For architecture and design notes, see the [README](../../README.md); for the security policy, see [SECURITY.md](../../SECURITY.md).

---

## 2. Install and build

There is no prebuilt installer. Build the app bundle from source:

```bash
git clone https://github.com/buddypia/my-computer-agent.git
cd my-computer-agent
./Scripts/bundle.sh
open build/MyComputerAgent.app
```

`Scripts/bundle.sh` builds a release binary, wraps it in `build/MyComputerAgent.app` with an `Info.plist` and entitlements, and signs it.

**Do not skip the bundle step.** macOS attributes permissions to a signed bundle identifier (`com.buddypia.mca`) and reads the permission prompt text from `Info.plist`. A bare binary built with `swift build` has neither. In particular, `AudioHardwareCreateProcessTap` fails on an unsigned binary without ever showing a prompt, which looks exactly like an app bug.

### Signing

`bundle.sh` picks a signing identity in this order: the identity you pass as the first argument, the `MCA_SIGN_IDENTITY` environment variable, a "Developer ID Application" certificate, an "Apple Development" certificate, and finally ad-hoc signing (`-`).

```bash
./Scripts/bundle.sh "Developer ID Application: Your Name (TEAMID)"
```

An ad-hoc signature is pinned to the binary hash. Every rebuild looks like a different app to macOS, so permissions are asked for again and stale entries may stop matching. Any real certificate (a free Apple Development certificate from Xcode ▸ Settings ▸ Accounts is enough) produces a stable identity and avoids this. After an ad-hoc rebuild, run `mca reset-permissions` and relaunch.

### Optional: put it in Applications

You can copy `build/MyComputerAgent.app` to `/Applications`. The command line tool is the binary inside the bundle (see [Command line](#8-command-line-mca)).

### Rebuilding while developing

```bash
./Scripts/run.sh
```

This rebuilds the bundle, stops the old process and relaunches. Plain `swift build` followed by `open` does not pick up your change: `swift build` does not update the bundle, and `open` on an already running menu bar app only re-opens Settings.

---

## 3. Permissions

| Permission | Why the app needs it | What breaks without it |
|---|---|---|
| **Accessibility** | Sends clicks and keystrokes for you; reads the text and structure of other apps' windows. | Talk to It can answer but not operate anything; the history stays empty. |
| **Screen Recording** | Lets Talk to It see the screen; screenshots for the OCR fallback, Explain, Snip, screen watch and the screen picker thumbnails. | Talk to It does not work; no OCR fallback for apps that expose no accessibility tree; windows do not appear in the picker. |
| **Microphone** | Hears what you ask for, and your side of a meeting. Also for Dictation and Live conversation. | You can still type your requests; in a meeting only the others are heard. |
| **Audio Capture** | Hears the others in a meeting, through a CoreAudio process tap (no virtual audio driver). | Cannot hear meeting participants. macOS reports no error: the others are simply silent. |

In System Settings ▸ Privacy & Security, Screen Recording and Audio Capture share the **Screen & System Audio Recording** pane. The Microphone grant is only needed when you start a voice session.

### Grant them from the running app, not from a terminal

macOS attributes a permission to the "responsible" process. For a binary started from a terminal, that is the terminal. A prompt answered from `mca doctor` therefore grants the permission to Terminal and leaves the agent with nothing.

1. Launch the app with `open build/MyComputerAgent.app` (or double-click it).
2. Click the sparkle icon in the menu bar, right-click for the menu, and choose **Permissions…** (this opens Settings ▸ Permissions).
3. Click **Ask macOS for everything**. macOS asks once per app identity. After that, use the buttons in the Permissions tab to jump to the right pane in System Settings. The tab refreshes as you flip each switch (**Recheck now** forces a refresh).
4. If macOS says a change needs a relaunch, quit the app from its menu (**Quit Copilot**) and open it again.

"My Computer Agent" only appears in the Screen Recording, Microphone and Audio Capture lists after the app has asked once. If it is missing, make sure the app is running and ask again from the Permissions tab.

The Permissions tab labels each item **Granted**, **Not granted**, or "Belongs to the terminal, not this app". It also warns when the app was started from a terminal, ad-hoc signed or unsigned.

`mca reset-permissions` clears this app's Microphone, Screen Recording, Accessibility and Speech Recognition grants (through `tccutil`) so that macOS prompts again.

---

## 4. First run

1. Open `MyComputerAgent.app`. There is no Dock icon and no window; a sparkle icon appears in the menu bar. On launch the app checks permissions and raises any prompts that are still needed.
2. Right-click the sparkle icon and choose **Settings…**. (Opening the app a second time also opens Settings.)
3. **Permissions** tab: grant the four permissions as described above.
4. **Models & Keys** tab: paste a Gemini key and click **Save** (see [API keys](#7-api-keys)). It takes effect immediately; no relaunch.
5. Press `⌃⌥V` and ask something about what is on your screen, for example "what is this?" with the pointer on it. The first time, macOS may download the speech model for your language; the pill shows it.
6. Then have it do something harmless: "open the calendar and show next week".
7. Optional check from a terminal: `build/MyComputerAgent.app/Contents/MacOS/mca doctor`.

Nothing that listens or looks at pictures is on after launch: the microphone is closed, and **Watch my screen** is off. See [Privacy model](#15-privacy-model).

---

## 5. Talk to It

Press `⌃⌥V` to speak or `⌥Space` to type, or choose **Talk to It** or **Type a Request…** in the menu. A pill appears at the top of the screen and says what is going on. It does not take the keyboard away from the app you are working in.

**What to say**

- A task: "reply to this that three o'clock is fine", "turn on dark mode", "put the dentist into my calendar, 7 January at ten".
- A question about the screen: "what does this error mean?", "how much is the invoice?". It answers in the pill and touches nothing.
- "Where do I change this?": it draws a frame around the place instead of clicking it.
- A term: "what is RAG?". It looks it up on the web.
- Something from a meeting, while it goes on or after it: "put the deadline they mentioned into my calendar".

"This", "here" and "that one" mean what the mouse pointer is on, or what is selected.

**While it works**

- The microphone stays on. The next sentence corrects or continues the task: "no, the other one", "and send it".
- **To stop it**: the button on the pill, `Esc` twice within a second, `⌃⌥V`, or say "stop". It also stops as soon as you use the mouse or the keyboard yourself. While you are talking to it, or a countdown is running, moving the mouse only points at things, and a click or a key stops it. Say or press **Go on** to continue.
- After 60 steps it pauses and asks whether to go on. When nothing it tries has an effect, it stops earlier and says what is in the way.
- The microphone turns off after a minute and a half without a word, and the pill goes away a few minutes later. For ten minutes after that it still knows what you were talking about.

**Before it does something that cannot be undone** — sending, publishing, deleting, installing, allowing, running a command in a terminal — the pill shows exactly what is about to happen and asks. Say "yes" or "no", or click. For a payment only a click counts.

With **Run operations without asking (auto mode)** turned on (Settings ▸ General ▸ Approval), a countdown of two and a half seconds replaces the question. Saying "no", stopping it or starting to speak holds it. Payments are still asked. What it reads on the screen can mislead it, so think twice before turning this on.

**What it will not do**

- Type into a password field. It asks you to do that.
- Look at or click in password managers, private browsing windows and anything else on your exclusion list.
- Start anything while a meeting is being listened to because of what somebody says there. During a meeting you write your requests.

**What is sent, and when.** Each look is a picture of the display the pointer is on, or of another one the task has led to, without excluded windows and without this app's own. With it go the name of the app and window in front, what the pointer is on, the text you have selected (secrets masked) and your words as text. After an input, the end of what the field now contains (secrets masked), or whether the switch is on, goes back as well. When you ask about the meeting you are in or have just left, its notes and transcript go along. They go to Google, or, without a Gemini key, to the provider whose key you added. The first picture is sent when the pill opens and a new one when you begin to speak, so that it is ready when you finish. Your voice is turned into text on this Mac.

**What it costs.** You pay your provider for what you use. A step sends one picture and gets a line back. In our tests a task of five or six steps cost about one and a half US cents with the default model.

---

## 6. Meeting assistant

Press `⌃⌥M`, or choose **Meeting Assistant…** in the menu. The first time, a short introduction says what it does and asks who you are; after that it starts at once.

**Two ways to listen** (in the introduction, or under **…** in the panel)

- **Online**: your microphone is you, and everything else this Mac plays is the others. It works with any meeting app, and nothing joins the call. Headphones are not necessary. Pause music and videos: they would be heard as the others.
- **In one room**: everybody is heard through the microphone. It cannot tell who is speaking, so telling it your name matters more.

Choose the **Language** the meeting is held in; it is not detected. If the last lines in the panel make no sense, change it in the menu next to them. When it is not your own language, a suggested reply comes in the language of the meeting with a translation.

**What you see**

| Part of the panel | What it is |
|---|---|
| **You could say** | When you are asked something, words to say, with what they rest on. **Shorter**, **Another** and **More** rewrite them. |
| **Terms** | Terms you may not know, explained, then checked on the web and given a source. |
| **What do I say?** (`⌃⌥R`) | Words for right now, even if nobody asked. |
| **Term** | Explains the term just used. |
| **So far** | Where the talk stands. |
| **Ask** | Two or three questions worth asking now. |
| Transcript | The last lines, or all of them with the arrow. |

**About you and the meeting** is the most useful thing to fill in: your name, your job, what the meeting is about and what you do not know well. With your name, it can tell a question to you from one to somebody else. The suggestions only use what was said and what you wrote there; for anything else they suggest that you check. When you are asked for an opinion or a choice, a line marked **In general** adds how such a question is usually decided.

Under **…** you can turn off the suggestions, the terms, or both. The buttons still work.

**Ending it.** Press `⌃⌥M` again or **End**. The notes appear: a summary, decisions, to-dos with names and dates, open questions and terms. The **Notes** button copies them as Markdown, and **Transcript** beside it copies what was said. Notes and transcript are only in memory: they are gone when the next meeting starts or the app quits. Until then, `⌃⌥M` or **Notes of the Last Meeting…** in the menu brings them back, and **Next meeting** below them starts the next one.

**What is sent.** Speech becomes text on this Mac; audio is neither stored nor sent. The transcript, what you wrote about yourself and, when the talk is about something on the screen, one picture of it go to your AI provider. A term to be checked is looked up with that provider's web search.

**Tell the others.** In many places and companies you need their consent to transcribe a meeting. **Copy a notice for the others** puts a sentence for the chat of the call on the clipboard. The panel asks to be left out of screen sharing, but not every tool respects that: do not rely on it.

---

## 7. API keys

Which features need which key:

| Provider | Setting name (id) | Environment variable | Role |
|---|---|---|---|
| Google Gemini | `gemini` | `GEMINI_API_KEY` (or `GOOGLE_API_KEY`) | Talk to It and the meeting assistant; the chat: classify, answers, vision and hard reasoning; Live conversation; Gemini Helium transcription; GUI grounding for actions (Gemini Decision 2). |
| OpenAI | `openai-compatible` | `OPENAI_API_KEY` | Stands in for Gemini in Talk to It and meetings; fallback for answers and vision in the chat (talks to `https://api.openai.com/v1`). |
| Anthropic | `anthropic` | `ANTHROPIC_API_KEY` | Fallback for answers and vision. With neither of the other two, it runs Talk to It and meetings, without web search. |
| TypeSafe AI (Jev) | `typesafe` | `TYPESAFE_API_KEY` | Stands in for Gemini Decision 2 in GUI grounding for actions when there is no Gemini key. Without either, a deterministic local semantic fallback is used. |

A Gemini key is created at [aistudio.google.com/api-keys](https://aistudio.google.com/api-keys). Turn on billing for its project: on the free tier Google may use what is sent, which includes pictures of your screen, to improve its products, and people may read it. An OpenAI key is created at [platform.openai.com/api-keys](https://platform.openai.com/api-keys) and needs a prepaid balance; a ChatGPT subscription does not include it. When the balance runs out, the pill says so and links to the page where you add to it.

With both keys, Talk to It and the meeting assistant use Gemini. To use OpenAI, put it first on the `vision` route in `config.json`.

For the chat, default routing uses Apple's on-device model for the "is this worth interrupting you?" gate, and `gemini-helium` for classify, answer, vision and hard reasoning, with Anthropic and OpenAI-compatible models as fallbacks for answers and vision. `mca doctor` prints the routing table and marks routes that cannot run.

### Adding a key (recommended way)

Settings ▸ **Models & Keys** ▸ **API keys**: paste the key, click **Save**. The app writes the keychain item itself, so it can read it back later without an "allow access?" dialog. The field never shows a stored key again; you can **Replace** or **Remove** it. Each provider shows where its key comes from: *In your keychain*, *From $VARIABLE*, or *No key*.

### How keys are stored (`SecretStore`)

Keys are not stored as plaintext. Each key is sealed with HPKE (RFC 9180, `P256_SHA256_AES_GCM_256`) to a P-256 key generated inside this Mac's Secure Enclave, and only the ciphertext goes into your login keychain. The provider name is bound as authenticated data, so a record cannot be moved from one provider's slot to another's.

- A key written by an older build is re-sealed automatically the first time it is read.
- Erasing the Mac or resetting the Secure Enclave makes stored keys unreadable (they are device-bound by design). Paste them again; the app tells you so instead of reporting "no key".
- On a Mac without a Secure Enclave, a software wrapping key is used and Settings says so in orange.

### Environment variables

If the variable is set to a non-empty value, it takes precedence over the keychain and is never written anywhere. Useful for development and for `mca` commands started from a shell.

- A menu bar app opened from Finder or `open` does **not** inherit variables from your shell profile. Use Settings for the app, and environment variables for terminal-started commands (including `mca mcp` started by an MCP client).
- The app does not read a `.env` file. The repository's `.env.example` is only a list of variable names; export them in your shell or your MCP client's configuration.

### Command line

```bash
mca auth set gemini        # prompts on stdin, so the key stays out of shell history
mca auth delete gemini
```

Providers: `gemini`, `anthropic`, `openai-compatible`, `typesafe`. A key stored with the CLI belongs to the CLI binary, so macOS asks for permission the first time the app reads it, which is easy to miss and looks like "no key". Prefer Settings.

---

## 8. Command line (mca)

The executable is inside the app bundle. Define an alias for convenience:

```bash
alias mca="/path/to/MyComputerAgent.app/Contents/MacOS/mca"
```

Run with no command to start the app (`mca run`). Global option, placed before the command: `--debug` or `-d` enables verbose logging (same as `MCA_DEBUG=1`).

| Command | What it does |
|---|---|
| `mca run` | Start the copilot and its menu bar item (default). |
| `mca doctor` | Read-only report: permissions, code signing, Apple Intelligence availability, which provider keys exist, the history database path and how many observations it holds, and routing. |
| `mca listen [seconds]` | Capture and transcribe for N seconds (default 20) and print the microphone and system-audio channels separately. |
| `mca capture [seconds]` | Wait N seconds (default 0), then read the focused window once and print what was extracted. Says when the window is excluded by the privacy filter. |
| `mca ask "question"` | One-shot question with current desktop context; the answer streams to stdout. |
| `mca search "terms"` | Search recorded history (with on-device query expansion). Prints up to 20 matches. |
| `mca operate "what to do"` | What Talk to It does, from a terminal. Asks y/n there before anything that cannot be undone; `--yes` agrees to all of it except payments. `--check` reports the permissions and which provider it would use; with points (`--check 200,300`) also what the app there says is at each. |
| `mca meeting …` | The meeting assistant on a recording (`--them`, `--me`, `--room`), on written lines (`--transcript`) or on live sound (`--live <seconds>`). |
| `mca act …` | Perform screen actions (see below). |
| `mca browser …` | Drive a Chromium browser by element references (see below). |
| `mca mcp` | Serve context and tools over MCP on stdio (see [section 9](#9-using-it-from-claude-code-and-codex-mcp)). |
| `mca auth set\|delete <provider>` | Store or remove a provider API key. |
| `mca setup` | Open the guided permission walkthrough (prefer Settings ▸ Permissions in the running app). |
| `mca reset-permissions` | Clear this app's TCC grants so macOS prompts again. |
| `mca help` | Show usage. |

Commands that run from a terminal (`doctor`, `listen`, `capture`, `ask`, `act`) report the **terminal's** permissions, not the app's. `mca doctor` prints a warning when it detects this.

### `mca act`

```text
mca act [options] [<goal>]
  --goal, -g <text>        Natural-language goal (implies --autonomous)
  --autonomous, -a         Plan subgoals and loop until done
  --max-steps, -s <n>      Step limit (default 20)
  --confidence, -c <0-1>   Minimum confidence (default 0.80)
  --dry-run, -n            Plan and decide without sending any clicks or keys
```

```bash
mca act "click the Search button"                                   # single step
mca act --goal "Open Safari and search for Tokyo weather" --dry-run # preview only
mca act --autonomous --max-steps 15 "Fill in the registration form"
```

This really moves the mouse and types. Start with `--dry-run`. Press Ctrl+C to halt an autonomous run. Non-dry runs need Accessibility permission for the terminal.

### `mca browser`

Drives a browser through its DevTools endpoint on `127.0.0.1` (ports 9222 and 9333 are probed), falling back to macOS Accessibility on the frontmost browser window. It opens its own tab and does not navigate your tabs.

```text
navigate <url> | snapshot [--filter T] [--max-depth N] | click <ref> | fill <ref> <text>
type [<ref>] <text> | press <key> | select <ref> <option> | scroll <ref> <percent>
act "<instruction>" | observe ["<instruction>"] | extract "<instruction>"   (these need a model)
text | url | title | tabs | tab new|switch|close | wait … | eval "<js>" | screenshot [path]
back | forward | reload
```

Run `mca browser help` for the full list.

---

## 9. Using it from Claude Code and Codex (MCP)

`mca mcp` runs a Model Context Protocol server over **standard input/output**. It opens no network port. The client starts it as a subprocess.

**Tools exposed**

| Tool | Purpose |
|---|---|
| `search_context` | Search what the user has seen and heard (query, last N minutes, app, limit). |
| `recent_activity` | What the user has been doing recently. |
| `conversation_history` | Recent transcribed conversation (`me`, `others` or `all`). |
| `computer` | Look at and operate the desktop: `screenshot` (returned as an image), mouse and keyboard at coordinates, `wait`. |
| `click_element` | Click a UI element by title or label. |
| `run_applescript` | Run AppleScript. |
| `inspect_ui_elements` | List actionable elements of the focused window. |
| `typesafe_act` | One GUI action from a natural-language goal. |
| `autonomous_act` | Multi-step goal with a step limit, confidence threshold and dry-run. |
| `browser_*` | Browser tools (navigate, snapshot, element, act, observe, extract, read, tabs, wait, evaluate), included unless browser automation is disabled in `config.json`. |

**Claude Code**

```bash
claude mcp add my-computer-agent -- /path/to/MyComputerAgent.app/Contents/MacOS/mca mcp
```

**Codex CLI** (`~/.codex/config.toml`)

```toml
[mcp_servers.my-computer-agent]
command = "/path/to/MyComputerAgent.app/Contents/MacOS/mca"
args = ["mcp"]
```

**Cursor** (`~/.cursor/mcp.json`, or `.cursor/mcp.json` in a project) — with computer use turned on:

```json
{
  "mcpServers": {
    "my-computer-agent": {
      "command": "/path/to/MyComputerAgent.app/Contents/MacOS/mca",
      "args": ["mcp", "--computer-use"]
    }
  }
}
```

**Computer use (look, act, check).** With `--computer-use`, any of these clients can drive the Mac the way Cursor's own Computer Use does: call `computer` with `{"action": "screenshot"}` to get an image of the main display, act with coordinates read off that image (`left_click`, `left_click_drag`, `scroll`, `type`, `key`, `wait`, …), then take another screenshot to check the result. Coordinates are in pixels of the latest screenshot, origin at its top-left. A display larger than 1568 px on the long edge or about 1.15 megapixels is shrunk before it is sent (the limits every Claude vision model accepts; set `MCA_SCREENSHOT_MAX_LONG_EDGE` and `MCA_SCREENSHOT_MAX_PIXELS` for a client whose model takes larger images), and the text that comes with the image says by how much; `mca` maps your coordinates back to the screen. `{"action": "zoom", "region": [x0, y0, x1, y1]}` returns part of the screen at full resolution for reading small text. Only the main display is captured. The actions and their parameters follow Anthropic's computer use tool, so clients written for it work unchanged. Run `mca doctor` first: its *Computer use (MCP)* section takes a test screenshot and shows its size.

Notes:

- The server reads the same history database as the app, so run the app (or have run it) first for there to be anything to search.
- Permissions are attributed to the program that launched the server (your terminal or editor). The computer-control tools need Accessibility for that program, and `screenshot` needs Screen Recording for it. For Cursor, grant both to Cursor itself. Searching history needs no special permission.
- **Dangerous tools are refused over MCP by default.** An MCP client has no way to show you a confirmation, so `run_applescript`, `computer` (including `screenshot`), `click_element`, `typesafe_act`, `autonomous_act` (when not a dry run), the browser tools that act on a page (`browser_navigate`, `browser_element`, `browser_act`, `browser_tabs` when it opens, switches or closes a tab, and `browser_read` when given a `path`) and `browser_evaluate` return an error. Reading tools (search, history, `inspect_ui_elements`, `browser_snapshot`, `browser_observe`, `browser_extract`, `browser_wait`, and `browser_read` / `browser_tabs` in their reading forms) work as usual. To allow the gated tools for a client you trust, set `"mcpAllowDangerousTools": true` in `config.json` and restart the client. See [SECURITY.md](../../SECURITY.md) section 5.
- **`--computer-use` is the narrower opt-in.** `mca mcp --computer-use` allows `computer` only (screen, mouse, keyboard). AppleScript, `click_element`, `typesafe_act`, `autonomous_act` and the browser tools that act on a page stay refused. The server prints a notice to stderr when it is on. Everything the connected agent sees on screen goes to that agent's model provider, so connect only clients you trust. Password-manager windows and the windows in your exclusion list are left out of screenshots.
- `click_element` inspects the frontmost window and clicks a uniquely matching element when `"mcpAllowDangerousTools": true` is set. When only `--computer-use` is on, use `inspect_ui_elements` and `computer`: the bounds it returns are in the same pixel space as `computer` coordinates, so an element's centre can be clicked as returned.
- `computer`, `click_element`, `run_applescript` and the act tools let the connected agent operate your Mac. Only connect clients you trust, and prefer `dry_run` for experiments.
- Provider keys are resolved the same way as in the app: environment variable first (for example `GEMINI_API_KEY`, inherited from the client's environment), then the keychain.

---

## 10. The menu bar item and the panel

The sparkle icon is the app. Click it for the menu.

- The icon shows a number when cards arrive while the panel is closed (**New Notices** in the menu shows them), and changes to a cursor-with-slash symbol while click-through is on. The tooltip describes the current state. A failed subsystem is listed at the top of the menu with a warning mark.

**Menu items**

| Item | Meaning |
|---|---|
| Talk to It | Listens for a question or a task (`⌃⌥V`). See [section 5](#5-talk-to-it). |
| Type a Request… | The same in writing (`⌥Space`). |
| Meeting Assistant… / Stop Listening and Write the Notes | Starts and ends listening to a meeting (`⌃⌥M`). See [section 6](#6-meeting-assistant). |
| Notes of the Last Meeting… | Only there when there are any. |
| Open the Chat… | Opens the chat window. |
| Settings… | `⌘,` while the menu is open. |
| Permissions… | Opens Settings ▸ Permissions. |
| Quit Copilot | `⌘Q` while the menu is open. |

**Under More**

| Item | Meaning |
|---|---|
| Show the Panel on the Desktop | Off (default): the panel is the popover. On: it becomes a floating window in a screen corner. |
| Collapse to a Bar / Restore the Panel | Shrinks the floating panel to a thin title bar. |
| Keep in Front of Other Windows | On: stays in front on every Space and over full-screen apps. Off: behaves like an ordinary window. |
| Let Clicks Pass Through | On: every click on the panel goes to the app behind it, including clicks aimed at its own buttons. Turn it off with `⌥⌘X` or this menu. |
| Position | Top or bottom, left or right. Dragging the panel (with click-through off) also works, and the dragged position is remembered. |
| Snip Screen & Explain… | Drag to select an area of the screen and have it explained. Esc cancels. |
| Clear Chat… | Deletes all messages after confirmation. |
| Choose a Screen to Watch… | Opens the screen picker. The title changes to show what is being watched. |
| Start a Live Conversation / Start Dictation | The two voice modes (see [section 13](#13-voice-language-and-speech-settings)). |

The window-related items (collapse, front, click-through, position) apply to the floating panel and are dimmed while it is off. All of these choices persist across launches. Settings ▸ **Panel** has the same switches plus **Let the panel appear in screenshots** (off by default; see [Privacy model](#15-privacy-model)).

---

## 11. The chat window

Open it with **Open the Chat…** in the menu or the **Chat** button on the panel. It opens centered and in front with the cursor already in the field. It is deliberately not modal: everything else keeps working. Press Esc to close it.

Answers and the agent's own observations land in one thread. Press Return to send. Right-click a message to **Copy**, **Delete this message**, or **Delete this and everything above**. The trash icon (or **Clear Chat…** in the menu) starts a new conversation after confirmation. The thread is held in memory for the session.

**Toolbar**

| Control | What it does |
|---|---|
| **Look at screen** | One-shot: click to explain the whole screen once. Use the menu arrow to **Select a region…** (drag to select). Works on canvas-drawn apps (diagrams, PDFs, video calls) because it uses a picture. |
| **Continuous Watch** | Turns the screen watch on or off (see next section). Shows *Watching* or *Looking…* while active. |
| Pin button | Opens the screen picker. Shows the pinned window or display, or the number of watched screens. |
| Interval menu | How often to look: every 15 seconds, 45 seconds or 2 minutes. |
| **Voice** | Click to start or end the current voice mode. Use the menu arrow to switch between **Dictation** (text reply) and **Live conversation** (bidirectional speech). |
| Trash | Start a new conversation. |

A bar of **Quick Presets** sits next to the message field, showing the current target. A preset runs once against the current target ("Execute Once"); its menu can also set it as the objective of the continuous watch, edit it, or delete it.

---

## 12. Watching your screen and the screen picker

### Continuous Watch

Off by default and off again at every launch. When on, the agent looks at the target on a timer and speaks only if it sees a mistake, an error, a risk or a faster way. The line under the thread says what it last did, so a quiet watch can be told apart from a broken one.

Nothing is sent for a screen that has not changed since the last look, for an app on the exclusion list, for this app's own windows, or while an answer you asked for is still streaming. Three failed looks in a row stop the watch and tell you why (for example a missing API key).

A pinned subject is compared as a coarse picture (a small greyscale reduction), so a blinking cursor is not a change but a finished build is. If a pinned window is closed or a pinned monitor is unplugged, the watch stops instead of moving somewhere else. While something is pinned, focus-driven captures are paused so that the pinned subject stays the newest thing in the history.

### The screen picker

Open it with the pin button in the chat, the **Screen** button on the panel, or **Choose a Screen to Watch…** in the menu. It shows live thumbnails (refreshed every three seconds while it is open) in two groups: **Windows** and **Entire screen**.

- Click a tile to select it. Double-click it, or press **Watch this** (Return), to apply. Applying also turns the watch on if it was off. Esc or **Cancel** closes the picker.
- **Focused window** follows whichever window is in front. A pinned **window** follows its content wherever you drag it. A pinned **display** holds a region of the desk and watches whatever is on it.
- The circle at the corner of a tile adds it to a multi-target selection; the button then reads **Watch N targets**. Each target has its own **purpose** menu (built-in purposes such as general advice, error diagnosis, summary and minutes, action items, code review, meeting support, AI CLI development monitoring, and spec/design checking, plus **Custom System Prompt…** for your own). The built-in purposes are written in Japanese.
- Excluded apps have no tile, and excluded windows are left out of a display's tile and out of what is sent. The picker's own window is hidden from screen capture.
- If the list is empty, Screen Recording is probably not granted.

`⌥⌘W` pins the window you are in without opening the picker (and starts the watch); pressing it again lets go.

### Snip

**Snip** (chat toolbar, panel, or menu) dims the screen so you can drag a rectangle. The selected area is sent to the model for an explanation. Esc cancels.

---

## 13. Voice, language and speech settings

This chapter is about the older voice features under **More** and about the language. For talking to the app, see [section 5](#5-talk-to-it).

### Two voice buttons

- **Dictation** (microphone): what you say is transcribed, then goes to the same chat model as a typed question, with screen context and tools. Whether audio stays on your Mac depends on the speech engine (below).
- **Live conversation** (waveform): Gemini hears you and answers out loud over one connection, and searches the web for current information. **Your microphone audio is streamed to Google for as long as the conversation is open.** It needs a Gemini key.

Press a button to start, press it again to end, press the other one mid-session to switch. `⌃⌥V` ends either of them. What the microphone heard is drawn as large type across the bottom of the screen you are working on, shown in the voice bar of the chat, and added to the conversation as a normal user message when the turn ends. Settled text and the engine's current guess are drawn at different strengths. You can turn the large caption off in Settings ▸ General ▸ **Voice**.

The microphone is not open at launch. It opens when you talk to the app, when a meeting is listened to and when a voice session starts, and closes when that ends. To keep it (and the system-audio tap) open all the time, turn on **Listen continuously** in Settings ▸ General ▸ **Audio** (off by default; may raise a microphone prompt and download a speech model).

### Language (Settings ▸ General ▸ Language)

- **Interface**: English, 日本語, 한국어, or **Match macOS** (default). This sets the language of the menus, Settings and permission screens, and the language the agent writes its answers and advice in. It applies immediately.
- **Engine for dictation** (Talk to It and the meeting assistant always recognise speech on this Mac): **Gemini Helium (Cloud / High Accuracy)** or **macOS (On-Device / Private)**. The default is Gemini Helium, which sends audio to Gemini for transcription; if no Gemini key is stored, the app uses the on-device engine instead. Choose **macOS (On-Device / Private)** if audio must never leave your Mac.
- **Speech Language**: Automatic (default), English, 日本語 or 한국어. **Automatic follows the interface language**; it does not detect which language you are speaking. Settings shows the resolved language (for example "Automatic → 한국어 (ko-KR)") and whether that language's on-device model is installed, still downloadable or unsupported. A first dictation that stalls for a while is usually a model download. If the language is unsupported on your Mac, Dictation will not start but Live conversation still works.

Changing the speech locale restarts transcription, so a few seconds of audio are lost at the switch. Error text from macOS and from model providers is shown as received, in its original language, and the `mca` command line is English only.

---

## 14. Keyboard shortcuts

Defaults (all global, all rebindable):

| Shortcut | Action |
|---|---|
| `⌃⌥V` | Talk to It; while it works, stop it |
| `⌥Space` | Type a Request |
| `⌃⌥M` | Meeting Assistant On / Off |
| `⌃⌥R` | What Should I Say? (during a meeting) |
| `⌥⌘H` | Show / Hide the Panel (the agent keeps watching) |
| `⌥⌘J` | Collapse / Restore the Panel |
| `⌥⌘X` | Let Clicks Pass Through (toggle) |
| `⌥⌘W` | Watch This Window (pin; press again to release) |

Other keys: `Esc` twice within a second stops Talk to It, or puts the pill away; `Esc` closes the chat window and cancels Snip and the screen picker; `Return` sends a message and applies the picker's selection; `⌘,` and `⌘Q` work in the menu bar menu while it is open. `⌘W` still closes windows as usual, because the whole chord including Option is what is registered.

**Settings ▸ Shortcuts** lets you record a new chord, clear a shortcut (the menu bar still works), or **Restore Defaults**. macOS gives a global chord to whichever app registered it first and tells nobody else, so the tab marks chords another app has taken, refuses a chord already bound to another action, and refuses chords macOS reserves for text editing (such as `⌘V`).

---

## 15. Privacy model

**Off at launch.** The microphone and the system-audio tap are closed until you talk to the app, start the meeting assistant or a voice session (or turn on Listen continuously). No picture of the screen is sent until you open the pill. **Watch my screen**, which sends pictures of the screen, is off and starts off at every launch.

**What the app records by default.** While Accessibility is granted, it reads the focused window's text on OS events (focus change, window title change, typing pause), falling back to on-device OCR when an app exposes no accessibility tree, and stores it in a local SQLite database. Spoken transcripts are stored when audio is captured. Observations older than 30 days are deleted automatically. Nothing is polled at a frame rate.

**What is never read or is filtered**

- Excluded apps and windows. By default these bundle IDs are skipped before anything is stored: 1Password, Bitwarden, Keychain Access, LastPass, Dashlane and Apple Passwords. Windows whose title contains `private browsing`, `incognito`, `シークレット`, `password`, `パスワード`, `sign in`, `2fa` or `one-time code` (case-insensitive) are skipped too. You can change both lists in `config.json` (see [section 16](#16-where-your-data-lives-and-how-to-delete-it)).
- Automation is hard-blocked in password managers (1Password, Bitwarden, Apple Keychain Access and Passwords, KeePassXC): the agent will not inspect or click in them.
- Password fields (`AXSecureTextField`) are skipped when reading windows and removed from the UI elements the automation tools see.
- On the automation path, UI labels and values are scrubbed with pattern matching before they reach a model: strings that look like API keys, bearer tokens or secrets, `sk-…`, `ghp_…` and `AKIA…` tokens, and 16-digit card numbers.
- On a pinned display, excluded windows are removed inside the capture itself, so they are absent from the picture rather than blurred.
- The app's own windows are hidden from screen capture so the agent does not read its own answers back. The floating panel can be made visible to capture with **Let the panel appear in screenshots** (off by default).

**What stays on the Mac and what can leave**

| Data | Where it goes |
|---|---|
| Captured window text, OCR, history, search index | Stays in the local database on your Mac. |
| On-device "worth interrupting?" gate | Apple's on-device model. Only items that pass it reach a cloud model. Without Apple Intelligence the gate falls back to a cloud model. |
| Talk to It: pictures of the display you are using, or of another one the task is on (from the moment the pill opens), the app and window in front, what the pointer is on, the selected text, the end of what is in a field it has just used, your words as text | Sent to Google, or to OpenAI or Anthropic without a Gemini key. On Google's free tier they may be used to improve its products. OpenAI is asked not to store them. |
| Talk to It and meetings: your voice, the others' voices | Turned into text on this Mac. Never stored or sent. |
| Meetings: the transcript, what you wrote about yourself, one picture of the screen when the talk is about it | Sent to the same provider. On this Mac they are in memory only, except for what you wrote about yourself, which is kept with the preferences. |
| Things looked up on the web | The question goes to the provider's web search. |
| Fast decisions and gating (GUI decisions in chat, `mca act` and MCP act tools including dry runs; proactive triage when Gemini is first on `.triage`; screen watch gating; `browser_act` selection; and meeting auto-reply/screen-reference/term gating when Gemini is active) | Sent to Google (`gemini-decision-2`) when a Gemini key is present, the route puts Gemini first, and `MCA_SYSTEM_ONE` / `MCA_EMBEDDING_GEMMA_URL` does not pick another backend or `offline`; low-confidence GUI decisions and screen watch gating include a 768 px screenshot. With only a TypeSafe key, non-meeting decisions go to TypeSafe without pictures (screen watch with a screenshot skips this gate and goes straight to the configured vision model). With no key, `MCA_EMBEDDING_GEMMA_URL`, or `MCA_SYSTEM_ONE=offline`, decided on this Mac or via the configured model route. |
| Questions you ask in the chat, with context and tool results | Sent to the model provider that answers (Gemini by default, then Anthropic or OpenAI-compatible fallbacks). |
| Pictures from Explain, Snip and Continuous Watch | Sent to a cloud vision model. |
| Dictation audio | On-device engine: stays on the Mac and only text is sent. Gemini Helium engine: audio is sent to Gemini for transcription. |
| Live conversation audio | Streamed to Google while the conversation is open. |
| API keys | Sealed to the Secure Enclave; ciphertext only in your login keychain. |

All cloud calls use TLS (HTTPS or WSS). The MCP server uses standard input/output only and opens no listening port. To report a vulnerability, see [SECURITY.md](../../SECURITY.md).

---

## 16. Where your data lives and how to delete it

| What | Location |
|---|---|
| History database (observations and search index) | `~/Library/Application Support/MyComputerAgent/context.sqlite3` (plus `-wal` and `-shm` files) |
| Optional settings file | `~/Library/Application Support/MyComputerAgent/config.json` |
| `mca browser` state | `~/Library/Application Support/MyComputerAgent/browser-cli.json` (and `chrome-profile/` only if the app launched its own Chrome) |
| Panel, shortcut, language, voice and watch preferences | Preferences domain `com.buddypia.mca` |
| API keys (ciphertext) and the wrapping record | Login keychain, services `com.buddypia.mca.providers` and `com.buddypia.mca.wrapping-key` |
| Permission grants | macOS privacy database (TCC), under System Settings ▸ Privacy & Security |

`config.json` is optional and is created when the app saves a setting. Any key you leave out keeps its default, and changes apply on the next launch. Useful keys: `retentionDays` (default 30), `excludedBundleIDs` (prefix match on bundle ID; setting it **replaces** the default list, so copy the defaults you still want), `excludedWindowPatterns`, `mcpAllowDangerousTools` (default `false`; `true` lets MCP clients run the tools that act on your Mac and browser without asking, see [section 9](#9-using-it-from-claude-code-and-codex-mcp)), `proactiveEnabled`, `typingPauseSeconds`, `minSecondsBetweenProactiveAlerts` and `browser`.

### Delete your data

Quit the app first (menu ▸ **Quit Copilot**). Deleting is permanent.

```bash
# History and settings file (delete the whole folder, or only context.sqlite3*)
rm -rf ~/Library/Application\ Support/MyComputerAgent

# Preferences
defaults delete com.buddypia.mca

# API keys
mca auth delete gemini        # repeat for anthropic, openai-compatible, typesafe

# Permission grants
mca reset-permissions
```

You can also remove each key in Settings ▸ Models & Keys (**Remove**). To remove the wrapping record, open Keychain Access, search for `com.buddypia.mca` and delete the items. Finally delete `MyComputerAgent.app`. You can clear the chat thread at any time with **Clear Chat…**.

---

## 17. Troubleshooting

Start with `mca doctor`. It reports permissions, signing, Apple Intelligence, keys, storage and routing. When run from a terminal it describes the terminal's permissions, so also check Settings ▸ Permissions in the running app.

**I see no window and no Dock icon.** That is normal. Look for the sparkle icon in the menu bar (it can hide behind the notch or in a crowded menu bar). Opening the app again opens Settings.

**A permission is switched on but still shows red, or says "Belongs to the terminal, not this app".** The app was started from a terminal, so macOS attributes the grant to the terminal. Quit it and launch with `open build/MyComputerAgent.app`. After toggling a permission, relaunch the app.

**Permissions are asked for again after a rebuild, or the switch looks on but the permission still fails.** An ad-hoc signature changes with every build. Run `mca reset-permissions`, relaunch, grant again, or sign with a real certificate (see [Install and build](#2-install-and-build)).

**"My Computer Agent" is missing from the Screen Recording, Microphone or Audio Capture list.** It appears only after the app has asked once. Make sure the app is running and click **Ask macOS for everything** in Settings ▸ Permissions.

**System audio capture fails without any prompt (unsigned binary).** `AudioHardwareCreateProcessTap` fails on an unsigned binary and macOS shows no dialog. `mca doctor` reports "unsigned", and `mca listen` prints that the binary is unsigned. Build with `./Scripts/bundle.sh`, run the bundle, and use a real signing identity.

**Apple Intelligence is not enabled.** `mca doctor` shows "on-device gate" with one of: this Mac does not support Apple Intelligence; Apple Intelligence is turned off in System Settings; the on-device model is still downloading. Turn it on in System Settings ▸ Apple Intelligence & Siri; Settings ▸ Models & Keys ▸ **On-device** has an **Open Apple Intelligence Settings** button when the problem is fixable. Without it, triage falls back to a cloud model and running cost rises. A Mac that is not eligible cannot use the on-device gate at all.

**The pill says that a key is needed, or the key is not accepted, or the credit has run out.** Follow its button. Add a key in Settings ▸ Models & Keys. An environment variable only reaches the app if the app was started from that environment. If a key was added with `mca auth set`, macOS may be waiting on an "allow access?" dialog; add it in Settings instead. If your Mac was erased or the Secure Enclave was reset, stored keys are unreadable and must be entered again.

**Talk to It does not hear me, or gets words wrong.** The pill shows what it understood. Check that Settings ▸ General ▸ Language has the language you speak: it does not detect it. Check the Microphone permission and which microphone is selected in System Settings ▸ Sound. You can always type (`⌥Space`).

**Talk to It stops by itself.** Any movement of your mouse or key press stops it; so does a pointing device that never rests. Say "go on".

**Talk to It says that a point is covered or hidden.** Another window is in front of the one you mean, or the app is on your exclusion list. Bring the window forward, or change the list (see [section 16](#16-where-your-data-lives-and-how-to-delete-it)).

**The meeting assistant does not hear the others.** The sound of the call has to come out of this Mac, headphones included. Check **Audio Capture** in Settings ▸ Permissions: without it macOS delivers silence and no error.

**The meeting assistant answers questions that were for somebody else.** Put your name into **About you and the meeting**.

**Dictation does not start.** Check Settings ▸ General ▸ Language: the speech model for the language may be downloading (wait) or unsupported on this Mac (use Live conversation, or change **Speech Language**). Check the Microphone permission. With the Gemini Helium engine and no Gemini key, the app uses the on-device engine.

**A shortcut does nothing.** Another app probably owns that chord. Open Settings ▸ Shortcuts; a taken chord is marked. Record a different one.

**The watch stopped by itself.** Three failed looks in a row stop it (a missing API key is the common cause), as does closing a pinned window or unplugging a pinned monitor. The line under the chat thread says why.

**An app or page is never read.** It may match the exclusion list. Windows titled with `sign in` or `password`, private-browsing windows, and password managers are skipped by design. `mca capture` says "EXCLUDED by the privacy filter" when this is the cause.

**The panel ignores my clicks.** Click-through is on. Press `⌥⌘X` (the icon shows a cursor with a slash).

**`mca act` says Accessibility permission is not granted.** Grant it to the terminal you run it from (System Settings ▸ Privacy & Security ▸ Accessibility), or use `--dry-run`.

---

## 18. FAQ

**Does it work without any API key?** Yes, for recording, local search and local GUI grounding. Talk to It and the meeting assistant need a Gemini key (or an OpenAI one, or, with less, an Anthropic one). The chat, vision, advice and Live conversation need at least a Gemini key (or another provider's key for answers).

**Does it upload my screen?** Window text and OCR stay in a local database. Text and pictures are sent to a cloud model only when you open Talk to It, when you ask a question, when a meeting is about something on the screen, when you use Explain, Snip or Continuous Watch, when the chat, `mca act` or an MCP client's act tool works out what to click (a dry run included), or when an item passes the on-device gate. See the table in [Privacy model](#15-privacy-model).

**Can I use it fully offline?** Recording, search, the on-device gate (with Apple Intelligence), on-device transcription (choose the macOS engine) and local GUI grounding work offline. Answers need a cloud model.

**How do I pause it?** Close the pill, end the meeting, turn off Continuous Watch, end any voice session, or quit with **Quit Copilot**. `⌥⌘H` only hides the panel; the agent keeps watching.

**What is the difference between Dictation and Live conversation?** Dictation turns speech into text and asks the normal chat model. Live conversation streams your voice to Gemini and answers aloud. See [section 13](#13-voice-language-and-speech-settings).

**Can the agent click and type for me?** Yes: that is what Talk to It is for (see [section 5](#5-talk-to-it)). `mca act`, the chat agent's tools and the MCP tools can as well. It can click, type, press keys, run AppleScript and write files. Use `--dry-run` to preview, and Ctrl+C to stop an autonomous run.

**Which languages are supported?** English, 日本語 and 한국어, for the interface, speech recognition and the agent's answers. Built-in screen-watch purposes are written in Japanese.

**Does it run on Intel Macs or older macOS?** No. It requires macOS 26 or later and Apple Silicon.

**Where do I report a security problem?** Privately, as described in [SECURITY.md](../../SECURITY.md). Do not open a public issue.
