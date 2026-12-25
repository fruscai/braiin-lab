# Braiin Lab

A small macOS menu bar overlay for open ChatGPT windows, Codex agents, side conversations and documents. This is an independent experimental project. It has no affiliation with OpenAI.

**Use it for monitoring.** Background writes to conversations owned by the desktop app remain experimental. Do not rely on the overlay for time-sensitive requests. Confirm decisions in the original chat.

## Run locally

Use a Mac with a current Swift compiler and the ChatGPT desktop app installed in Applications. The reader depends on the bundled Codex CLI and local history schema. No package installation or cloud API key is required.

1. Review the source, especially [the security notes](SECURITY.md).
2. Run `sh build.sh` in this directory, then open the numbered app printed by the build.
3. Running Codex chats and pins are available while window access is off. Choose **Open Accessibility Settings** in the panel and enable the numbered copy for window discovery. If it is missing, drag the app from the card into the list. Braiin checks permission automatically. Visit the Spaces you use once so macOS exposes their windows. The flask in the menu bar toggles the panel.

The app scans windows every two seconds. While the first scan runs or the connection recovers, Braiin can show running Codex chats using local Desktop activity. The chat identity, account, catalog title and current turn must agree. These rows can show saved messages and Goal status. Editing requires a full connection.

A separate read-only watcher follows local Codex activity for watched conversations, including collapsed rows. It listens for file changes and rechecks every two seconds. New message indicators start after the first reading and clear when you open the row. A running row can show the last recorded event type. Regular ChatGPT rows can indicate a catalog update before the window renders a reply. Window discovery, previews and interactive controls still depend on what Desktop exposes. An update may take longer if the desktop app is busy. Open a row for the last two available messages in chronological order. Long messages expand in place. Select a document to open its window. Pin a chat to keep it visible. Closing a window does not archive history or stop a turn. A verified request may keep a row visible.

## Delivery limits

- Chat activity and Goal state are independent. A paused Goal can coexist with an ordinary running response.
- Steer targets a running Codex turn. It requires the matching owner connection or a working native composer. It never silently queues a later turn. A separate app server can read persisted history without controlling the current turn.
- Paste a sentence, six-point JSON or a copied `/goal` command into Edit Goal. The editor removes the command prefix. If the JSON exceeds 4,000 characters, it removes whitespace outside strings before checking the limit. Save & Start requests an active Goal, then checks the stored wording and state. A locked chat can refuse edits. Drafts stay in memory until quit.
- For regular ChatGPT messages, Lab checks the selected window for a new matching message from you. If it cannot distinguish the message from an earlier one, check the chat before sending again.
- An ordinary question needs a live form. For a single question with matching text and choices in the same chat, selecting an option attempts to send it immediately. Lab checks the saved reply against the question ID and the selected answer. Use Reply in Codex for other questions and Review in Codex for confirmed permission requests. Lab never grants permission on your behalf.
- The UI and history schema can change. If a control is unavailable or a request is ambiguous, use the original conversation. Never retry an uncertain submission without checking it first.

## Update and verify

Choose **Check for Updates** in the app menu to check [GitHub releases](https://github.com/fruscai/braiin-lab/releases). When a newer numbered stable version is available, the menu links to the release list. Source commits alone do not count as releases. Installation is manual. Review changes, preserve drafts, quit Lab, run `git pull --ff-only` from your clean checkout, then rebuild and reopen. A previous bundle stays beside the new build. A new ad hoc signature may require fresh Accessibility permission. A local signing identity can be selected with `BRAIIN_SIGN_IDENTITY`.

Run `sh verify.sh` from a Git checkout to check the staged file list, common private-data patterns, sizing transitions, compiled controls, input event imports, package contents, version and signature in a temporary directory. This does not launch ChatGPT, trigger UI actions or prove message delivery.

For live acceptance, use owner-approved existing chats only. Compare the visible title and active turn, move to another Space while leaving that window unminimized, and verify each user-initiated change in the original conversation. A successful Steer must reach the same turn exactly once. A Goal edit must persist with the requested status. Confirm an answered question disappears on both sides. Check that focus and unrelated windows are unchanged.

For an MCPFS catalog, use this file as the canonical source for `project://braiin-lab/README.md` with projection `resources/project/braiin-lab/README.md`. No mount or extra copy is needed.

## Preserve working controls

Click the flask or bell to hide or show the panel. Right-click it for Minimize, Restore, Compact Size and Quit. A hidden panel stays hidden when a request arrives. The menu bar icon still signals a request.

The build checks compiled labels and action references before replacing a copy. This catches removals but cannot prove clicks work. Keep the current app until the candidate passes real checks. Preserve a verified rollback copy before switching.

- From both sizes, minimize, restore and resize again. Check actual window dimensions and that a draft and the selected conversation survive.
- Drag between displays, switch Spaces and repeat. Hide from the menu bar, verify the panel stays hidden as activity arrives, then show it and test the independent right-click controls.
- Verify real Agent, Thread and Document rows, pins, parent links, two-message ordering, new activity, reload, opening and closing the intended window.
- Check Goal editing, play, pause, removal, message delivery and questions only with explicitly authorized real actions. Compare results in the original chat. Check that no unrelated app receives focus or input. Record untested items as pending.
