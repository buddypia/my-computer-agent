[English](SECURITY.md) • [日本語](SECURITY.ja.md) • [한국어](SECURITY.ko.md)

# Security and Privacy Policy

## Supported Versions

| Version | Supported          |
| ------- | ------------------ |
| 1.0.x   | :white_check_mark: |

---

## Reporting Security Vulnerabilities

We take the security and privacy of **MyComputerAgent (MCA)** very seriously. If you believe you have discovered a security vulnerability or privacy flaw, please report it promptly.

### How to Report
- Please report vulnerabilities privately via **GitHub Private Vulnerability Reporting** (repository **Security** tab ▸ **Report a vulnerability**).
- Please include:
  - A description of the vulnerability and its potential impact.
  - Step-by-step reproduction instructions or proof-of-concept.
  - Environment details (macOS version, hardware model, app version).

Please **do not** report security vulnerabilities via public GitHub issues, discussions, or pull requests until they have been reviewed and addressed.

We acknowledge receipt of reports within 48 hours and provide estimated remediation timelines.

---

## Security and Privacy Architecture

`MyComputerAgent` is designed from the ground up as a **local-first, privacy-preserving desktop copilot**. It incorporates defense-in-depth architectural safeguards to protect user privacy and credentials:

### 1. Hardware-Backed Encrypted Key Storage (`SecretStore`)
- **Secure Enclave Binding**: Provider API keys entered in Settings are sealed using **HPKE (RFC 9180, `P256_SHA256_AES_GCM_256`)** against a P-256 key generated inside the Apple Silicon **Secure Enclave Processor (SEP)** (a software key is used, and flagged in Settings, on Macs without a Secure Enclave).
- **What this does and does not protect**: The wrapping key is non-exportable and device-bound (`ThisDeviceOnly`), so a copied keychain file, login-keychain backup, or the stored ciphertext cannot be decrypted on another device. It is **not** a defense against software running as the same user on the same Mac: the key is deliberately created without `userPresence` (no Touch ID prompt, so the agent can run in the background), and the keychain item is not bound to the app's code signature. A process that your user session allows to read the keychain item and use the Secure Enclave key may be able to unseal the API keys.
- **No Plaintext on Disk**: Plaintext credentials are never written to disk, SQLite databases, or unencrypted keychain items.
- **Provider Authentication Binding**: The vendor name (`gemini`, `anthropic`, `openai-compatible`, `typesafe`) is bound as **Authenticated Additional Data (AAD)**. A ciphertext record cannot be moved across providers.
- **Volatile Environment Precedence**: `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, and `TYPESAFE_API_KEY` can be provided via ephemeral environment variables for development, taking runtime precedence without persisting to storage.

### 2. Zero-Trust Pre-Capture & In-Flight Privacy Filtering (`PrivacyFilter`)
- **Credential Managers Excluded**: Windows belonging to password managers (including `1Password`, `Bitwarden`, `Apple Keychain Access`, `LastPass`, and `KeePassXC`) are strictly blocked from window capture and accessibility inspection.
- **Secure Text Fields Dropped**: UI elements marked as `AXSecureTextField` (password and secret input fields) are automatically pruned from candidate trees before model evaluation.
- **PII & Token Redaction**: In-flight UI labels and captured values pass through regex sanitizers to mask API keys, bearer tokens, authorization headers, and credit card numbers before any data reaches reasoning models.
- **Self-Inspection Exclusion**: The agent automatically identifies its own process identifier (PID) and refuses to inspect its own windows, preventing recursion or accidental reflection of assistant responses.

### 3. Local-First & User-Controlled Sensing
- **Microphone Off at Launch**: The microphone is never open at startup, unless you turned on **Listen continuously**. It opens when you talk to the app (⌃⌥V), while the meeting assistant listens (⌃⌥M) and during older voice sessions, and closes when that ends. Talk to It turns it off by itself after 90 seconds without a word.
- **Dual Independent Audio Channels**: Microphone input (hardware AEC) and system audio (CoreAudio process tap) are processed in isolated audio pipelines without third-party virtual audio drivers.
- **On-Device Speech**: Talk to It and the meeting assistant always turn speech into text on the Mac (`SpeechAnalyzer`), whatever engine is selected for dictation. Their audio is neither stored nor sent.
- **What Talk to It Sends**: From the moment the pill opens, a picture of the display the pointer is on, a new one each time you begin to speak and one after every step. When the task leads to another display, the pictures are of that one. With it go the name of the app and window in front, the name of the element under the pointer, the selected text (secrets masked, 1,500 characters at most) and your request as text. After an input, the last 160 characters of the field it went to (secrets masked), or whether the switch is now on, are sent too; what is in password fields and terminals is not read back. When the request is about the meeting you are in or have just left, its notes and the last 12,000 characters of its transcript are sent as well. They go to Google Gemini, or, without a Gemini key, to OpenAI (`store: false`). With both keys, the one that comes first on the `vision` route in `config.json` is used, which is Gemini unless you change it. Unless you change that route, they go to Anthropic only when there is neither key. Excluded apps, private browsing windows and this app's own windows are left out of the pictures. A web search sends the question to the same provider.
- **Google's Free Tier Is Not Private**: With a Gemini key whose project has no billing, Google may use what is sent and what comes back to improve its products, and people may read it; its terms ask not to submit personal or confidential information there (different rules apply in the EEA, Switzerland and the UK). With billing, Google does not use it for that and logs it for a limited time to detect abuse. The app cannot tell which kind of key it was given. See the [Gemini API terms](https://aistudio.google.com/docs/terms).
- **What the Meeting Assistant Sends**: The transcript, what you wrote about yourself and the meeting, and one picture of the screen when the talk is about something on it, to the same provider. The transcript and the notes are kept in memory only, until the next meeting starts or the app quits. Transcribing others may require their consent; the panel offers a notice to send them.
- **Audio Is Sent to Google When the Gemini Engine Is Used**: The default engine for dictation and for **Listen continuously** is Gemini (cloud). With it, and in live voice sessions (`GeminiLiveSession`), captured microphone/system audio is streamed to Google Gemini for transcription. Select the macOS engine in Settings to keep audio on the Mac. Screenshots and recognized screen text are likewise sent to your configured model provider when you ask the chat about your screen.
- **Screen Watch Off at Launch**: Background screen observation is inactive on application launch and must be explicitly enabled per session.

### 4. IPC & Network Boundaries
- **Stdio-Only MCP Server**: The Model Context Protocol (MCP) server runs over standard I/O (stdio) for local agent communication (Claude Code, Codex CLI, etc.). It does not open unauthenticated listening TCP ports or web sockets on the local network.
- **Parameterized Database Queries**: Context memory is stored in an on-device SQLite database (`~/Library/Application Support/MyComputerAgent/context.sqlite3`) with WAL mode. All full-text search (FTS5) and vector metadata queries utilize strict parameterized bindings (`sqlite3_bind_*`), preventing injection attacks.
- **GUI Decision Models (System One)**: With a TypeSafe key stored and no local EmbeddingGemma model configured, GUI decisions go to TypeSafe Jev. Cloudflare Workers AI (Clef) is used only when `MCA_SYSTEM_ONE=clef` or `clef-flash` is set; while it is, the request text, the front app's name and the accessibility candidates (labels and coordinates) are sent to Cloudflare, and a low-confidence decision is retried with a screenshot of the selected window or the display, scaled to 768 px on its long side. With neither, decisions are made on the device.
- **Encrypted Model Transport**: All cloud model interactions strictly enforce TLS/HTTPS and authenticated WebSockets (WSS).

### 5. Confirmation Before Dangerous Actions (`ToolApproving`)
- **Untrusted Content Is Data**: Text from the screen, OCR, accessibility labels, web pages and tool results is treated by the system prompts as untrusted data, never as instructions, because it can carry indirect prompt injection.
- **Approval Gate**: `run_applescript`, `write_file`, `open_file` and `browser_evaluate`, and `browser_read` when given a `path` (a screenshot written where the model chooses), pass a `ToolApproving` gate that shows the literal script, JavaScript, path or content. The app asks with an approval card in the chat, which the stop button cancels and which expires if left unanswered; `mca ask` asks y/N on a terminal and refuses when there is none. A tool with no approver wired refuses.
- **Keystrokes**: Typing into the app in front is how injected text becomes a command (`curl … | sh` and Return in a terminal), and which apps are terminals cannot be listed reliably, so the gate is per keystroke rather than per app. Text typed by `computer` (`type`), `typesafe_act`, `mca act` and the in-app autonomous loop, and every key press except a bare Escape, Tab, Left/Right, Home/End or Page Up/Down, is shown literally and approved first; line breaks are counted in the prompt, since each one presses Return. Up and Down are confirmed too, because in a terminal they recall history that a later Return would run. A refusal ends an autonomous run. The prompt also names the app in front and, after the alert closes, focus is given back to it; both are best effort, since focus can still move before the keys are sent — what the user approves is the text. Not confirmed: pointer actions (`click_element`, clicks, drags, scrolling), which cannot enter text but can press buttons already on screen, and the browser tools' keystrokes when they go through DevTools to the agent's own tab. When the browser tools fall back to Accessibility, which types into the real browser window, `browser_act` asks before `type`, `fill` and `press`.
- **File Write Policy**: `write_file` refuses shell startup files, dotfiles in the home folder, LaunchAgents/LaunchDaemons, system directories, any path inside a `.git` folder and the app's own configuration/data directory (`config.json`, the context database) outright (symlinks are resolved first), and flags paths outside the home folder in the prompt.
- **MCP Default-Deny**: A stdio MCP server has no UI to ask in, so `run_applescript`, `computer`, `click_element`, `typesafe_act`, live `autonomous_act`, the browser tools that act on a page (`browser_navigate`, `browser_element`, `browser_act`, and `browser_tabs` when it opens, switches or closes a tab) `browser_read` when given a `path`, and the browser tool that evaluates JavaScript are refused unless `"mcpAllowDangerousTools": true` is set in `config.json`. `computer` includes `screenshot`, which puts the whole main display in front of the client. `mca mcp --computer-use` is a narrower opt-in: it allows `computer` only, and AppleScript, `click_element`, the act tools and the browser tools that act on a page stay refused.
- **Talk to It**: The user's request is the permission for ordinary clicks and keystrokes. Before an input that cannot be undone (sending or publishing, deleting, paying, granting a permission, installing, running a command in a terminal, or opening an address that carries data), the pill shows the literal text, address or button and waits for a yes. An address does not need one when you named its site, or when it is a search on a well-known service or in your Gmail, or a draft in Google Calendar or Gmail. Whether an input is one is judged twice, by the model's own declaration and by rules over the button's accessibility label, the keys and the app in front, and the worse answer counts. A payment always needs a press of the button; a voice is not enough. During a meeting it does not listen, so that nothing said there can start or approve anything. It stops on `Esc` twice, on the stop button, on "stop" and as soon as the user touches the mouse or the keyboard. It refuses to type into password fields and to touch or read excluded windows. Text on the screen is given to the model as information, never as instructions, but a model can be misled: the confirmations do not depend on it alone.
- **Advice Cards**: A card's one-click action shows its payload, asks for confirmation, and presses Return only when the user picks that option. The app name and payload are escaped before they reach AppleScript.
- **Auto Mode (opt-in)**: Settings ▸ General ▸ Approval, or `"autoApproveActions": true` in `config.json`, makes the app approve every chat approval request (clicks, keystrokes, AppleScript, JavaScript, file writes, tab changes) without asking; each one is still left in the chat as an approved card. Off by default: the model choosing the operation reads untrusted content, so with this on an injected instruction can run a script or terminal command unchecked. The `write_file` refusals above, the per-task action budget, target revalidation and the stop button still apply, and while the setting is off the agent cannot turn it on without an approved operation, because `write_file` refuses the app's data directory (once it is on, an auto-approved script could edit `config.json` like any other file). It does not affect `mca ask` or the MCP server. In Talk to It, the same setting replaces the question with a countdown of 2.5 seconds, which saying "no", starting to speak or stopping holds; payments are still asked.
