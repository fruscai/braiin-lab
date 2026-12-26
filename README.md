# Braiin Lab

[Contributing](#contributing) · [Security and privacy](SECURITY.md) · [Source history](https://github.com/fruscai/braiin-lab/commits/main/)

A small macOS menu bar overlay for open ChatGPT windows, Codex agents, side conversations and documents. This is an independent experimental project. It has no affiliation with OpenAI.

**Use it for monitoring.** Background writes to conversations owned by the desktop app remain experimental. Do not rely on the overlay for time-sensitive requests. Confirm decisions in the original chat.

## Run locally

Use a Mac with a current Swift compiler and the ChatGPT desktop app installed in Applications. The reader depends on the bundled Codex CLI and local history schema. No package installation or cloud API key is required.

1. Review the source, especially [the security notes](SECURITY.md).
2. Run `sh build.sh` in this directory, then `open "Braiin Lab.app"`.
3. Allow Accessibility for the copy you built if you want to monitor open windows. Visit the Spaces you use once so macOS exposes their windows. The flask in the menu bar toggles the panel.

The app scans windows every two seconds. A separate read-only watcher follows local Codex activity for watched conversations, including collapsed rows. It listens for file changes and rechecks every two seconds. New message indicators start after the first reading and clear when you open the row. A running row can show the last recorded event type. Regular ChatGPT rows can indicate a catalog update before the window renders a reply. Window discovery, previews and interactive controls still depend on what Desktop exposes. An update may take longer if the desktop app is busy. Open a row for the last two available messages in chronological order. Long messages expand in place. Select a document to open its window. Pin a chat to keep it visible. Closing a window does not archive history or stop a turn. A verified request may keep a row visible.

## Delivery limits

- Chat activity and Goal state are independent. A paused Goal can coexist with an ordinary running response.
- Steer targets a running Codex turn. It requires the matching owner connection or a working native composer. It never silently queues a later turn. A separate app server can read persisted history without controlling the current turn.
- Save & Start requests an active Goal, then checks the stored wording and state. A locked chat can refuse edits. A preview is not evidence of a saved change. Drafts are held in memory and can be lost on quit.
- Ordinary questions and permission requests are separate. For a supported choice, clicking it attempts to send that answer immediately. Check the original chat if delivery is uncertain. Handle permission decisions in Codex.
- The UI and history schema can change. If a control is unavailable or a request is ambiguous, use the original conversation. Never retry an uncertain submission without checking it first.

## Update and verify

Choose **Check for Updates** in the app menu to check [GitHub releases](https://github.com/fruscai/braiin-lab/releases). When a newer numbered stable version is available, the menu links to the release list. Source commits alone do not count as releases. Installation is manual. Review changes, preserve drafts, quit Lab, run `git pull --ff-only` from your clean checkout, then rebuild and reopen. A previous bundle stays beside the new build. A new ad hoc signature may require fresh Accessibility permission. A local signing identity can be selected with `BRAIIN_SIGN_IDENTITY`.

Run `sh verify.sh` from a Git checkout to check the staged file list, common private-data patterns, build and signature in a temporary directory. This does not launch ChatGPT, trigger UI actions or prove message delivery.

For live acceptance, use owner-approved existing chats only. Compare the visible title and active turn, move to another Space while leaving that window unminimized, and verify each user-initiated change in the original conversation. A successful Steer must reach the same turn exactly once. A Goal edit must persist with the requested status. Confirm an answered question disappears on both sides. Check that focus and unrelated windows are unchanged.

For an MCPFS catalog, use this file as the canonical source for `project://braiin-lab/README.md` with projection `resources/project/braiin-lab/README.md`. No mount or extra copy is needed.

## Finding a missing window

[Reader.swift](Reader.swift) discovers windows and checks their controls. [Stack.swift](Stack.swift) renders the panel. [GoalEditor.swift](GoalEditor.swift) contains the goal editing view. Start with the reader when a window is missing and the panel when a matched row displays incorrectly.

On macOS, run `sh verify.sh` from a Git checkout with the Swift compiler installed. It builds the staged index in a temporary directory, checks the signature and validates the bundle. The final line is `Clean bundle verification passed`. The script does not launch the overlay.

**Troubleshooting.** An unexpected path error concerns the Git index. Inspect `git diff --cached --name-only` and compare it with the list in [verify.sh](verify.sh). An empty panel after launch is a separate issue. Check the running copy’s Accessibility access before changing discovery code.

Read [Security and privacy](SECURITY.md) before allowing access. A successful build does not establish that a window belongs to the intended conversation.

## Contributing

For a window discovery change, describe the window type and the expected row. Use fictional titles and omit message previews. The short checks below validate the scripts and property list only. Use the full build check above before trying the menu bar app.

From the repository root, run the following check in a POSIX shell.

```sh
sh -n build.sh && sh -n verify.sh && plutil -lint Info.plist
```

Keep the staged file check intact. Report the macOS and Swift versions, the failing step and whether the window was minimized. Do not attach the window contents.

## Source status

**December 26, 2026.** The temporary macOS build passed the property list and signature checks. Accessibility, window matching and message delivery require a separate live session.

No GitHub release was published as of this check. Use the source history above to identify the revision you tested.
