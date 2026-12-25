# Security and privacy

This is a source preview. The public package excludes personal configuration, app bundles, transcripts, permission hooks, screenshots, credentials and branding assets. It uses macOS frameworks and the CLI supplied with the local desktop app.

Keep a locally customized app private. Its Info.plist can contain thread IDs, icon assignments and a local bundle identifier. Build public copies from the reviewed Git index. The verification script checks the public app’s metadata against the tracked Info.plist and restricts the package to the executable, metadata and code signature.

- Accessibility allows inspection of window controls and visible content. Use only on a trusted Mac. The overlay can display private text. Screen sharing protections vary.
- Local SQLite history is opened read-only. Window titles, IDs, activity, message excerpts, document links and Goal data are used for matching. Preferences can contain pinned identifiers, legacy dismissal markers and panel position. Review local diagnostics before sharing them.
- The separate history reader runs with network access denied. A verified local owner connection can control a live turn. Messages and Goals sent through Codex are handled by the configured service. Check for Updates contacts the public GitHub releases endpoint only at your request. It sends no conversation data, local version or GitHub credentials. Installation is manual.
- Native actions rely on accessible controls. Matching a title alone cannot establish ownership. Window or control changes can still cause failures. Lab targets individual controls directly. If Desktop does not accept a native action, Lab leaves it unconfirmed. It does not fall back to moving the pointer, clicking screen coordinates or typing into the foreground app.
- The app does not install hooks, alter trust settings, grant permissions, or implement unattended approvals. The build is locally signed and is not notarized. Inspect the source before granting access.
- Revoke Accessibility and quit the app to stop monitoring. Keep private data out of issues. Report vulnerabilities privately to the repository owner with a minimal description and redacted evidence.

The verification script is a limited check. It does not replace a security audit or a live test.
