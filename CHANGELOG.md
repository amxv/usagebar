# Changelog

`scripts/release-mac.sh` publishes each section as the notes of its GitHub release.

## 0.1.4

- Nothing looks or works differently. usagebar is now built with a newer compiler (Swift 6.4.4), with stricter checks that its background work and its menu never touch the same data at the same time.

Update by running the install command again:

```bash
curl -fsSL https://usagebar.ashray.xyz/install.sh | bash
```

## 0.1.3

- usagebar is now signed with its own certificate, which stays the same in every release. macOS sees each update as the same app, so approvals such as Start at Login carry over. This one update changes the signature, so macOS may ask you to approve something one more time.
- The installer checks that certificate and puts the previous version back if an update fails.
- usagebar stays in `~/Applications`, with your settings as they are.

Update by running the install command again:

```bash
curl -fsSL https://usagebar.ashray.xyz/install.sh | bash
```

usagebar is not notarized (no Apple Developer ID). The script installs it without a Gatekeeper prompt, but a copy downloaded through a browser may be blocked.

## 0.1.2

- Simpler menu: the usage rows, Refresh Now, a **Configure** submenu (Menu Bar Style, Start at Login, Claude config folder) and Quit. Hover Refresh Now to see when the numbers were last updated.
- Apple silicon only.

## 0.1.1

- Safer token refresh: usagebar refreshes Claude Code's sign-in only when it has proved it can save the new credential.
- Start at Login toggle in the menu.
- One-line installer with checksum verification.
- Finds Claude Code's config and Keychain entry for the default folder, `CLAUDE_CONFIG_DIR` and file-based credentials.
