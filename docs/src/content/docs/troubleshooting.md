---
title: Troubleshooting
description: What each message in usagebar's menu means and what to do about it, plus how to see what usagebar is doing.
order: 6
category: Reference
---

Most problems show up as a line in usagebar's menu, just above **Refresh Now**. It only appears when something is wrong. Start there.

## The menu says…

### "Waiting for usage…"

usagebar has no numbers yet. It reads right after launch, so this normally lasts a moment. If it stays, look for a problem line below it.

### "Claude Code credential not found for ~/.claude"

usagebar found no Claude Code sign-in for that config folder.

- If you haven't signed in to Claude Code on this Mac, run `claude` and sign in.
- If you use a custom config folder, check the **Claude config:** line under **Configure** in the menu. If it shows the wrong folder, see [Which Claude config folder](/docs/on-your-mac#which-claude-config-folder).

### "Claude Code sign-in expired; run claude to sign in"

The endpoint rejected the token and a refresh could not fix it. Run `claude` and sign in again. usagebar picks up the new credential on its next read.

### "Waiting for Claude Code to refresh its sign-in (…)"

The token has expired, and usagebar decided a refresh would not be safe, for the reason in brackets (for example a locked Keychain, or a credential too large to save safely). It sent nothing. Use `claude` once: Claude Code refreshes its own sign-in and usagebar uses the new token. [Why usagebar is this careful](/docs/on-your-mac#token-refresh-and-why-it-cant-sign-you-out).

### "Claude Code is refreshing its sign-in; retrying"

Claude Code holds its refresh lock right now. usagebar backs off and tries again. Nothing to do.

### "Refreshed Claude Code's sign-in but could not save it yet; retrying"

usagebar refreshed the token but could not write it back. It keeps the new token in memory and retries the save on every read. If this persists, check that your login Keychain is unlocked.

### "Rate limited until 10:42"

The usage endpoint asked usagebar to wait. The budget is shared with every Claude Code session on your account, so a busy day can hit it. usagebar waits until the time shown (Refresh Now is greyed out until then), then carries on with wider spacing. See [How freshness works](/docs/freshness).

### "usage endpoint returned HTTP 403" or another status

The endpoint refused the read for a reason other than sign-in or rate limiting. usagebar retries after its normal spacing. If it persists, check that Claude Code itself works and that `/usage` in Claude Code shows numbers.

### "usage schema changed: …"

The endpoint's answer no longer has the shape usagebar understands. The endpoint is not publicly documented and can change. Update usagebar (run the install command again) and, if that doesn't help, [open an issue](https://github.com/amxv/usagebar/issues).

### "cannot watch …"

usagebar couldn't set up its watch on the config folder. It won't notice Claude Code activity, but still reads on launch, on wake, when you open the menu and every 15 minutes. Check that the **Claude config:** line under **Configure** shows the folder Claude Code really uses.

## The item is dimmed

The numbers are more than 30 minutes old. The menu's problem line says why.

## The numbers look stale or wrong

- Hover over **Refresh Now** in the menu: the tooltip says how old the numbers are and where they came from. `Claude Code cache` means they came from Claude Code's own last read.
- Choose **Refresh Now** (⌘R).
- Usage from claude.ai or other machines shows up on the next read: usagebar reads at least every 15 minutes, and whenever Claude Code is active on this Mac.
- If you use several Claude Code config folders, make sure usagebar watches the one you're using.

## macOS won't open the app

If you downloaded the archive with a browser, macOS blocks the first launch because the app is not notarized. Allow it under **System Settings → Privacy & Security → Open Anyway**, or install with the `curl` command, which isn't affected. See [Install](/docs/install#apple-could-not-verify-the-first-time-you-open-it).

## Start at Login doesn't stick

If **Configure** in the menu shows **Start at Login (allow in System Settings…)**, approve usagebar under **System Settings → General → Login Items**. See [Start at Login](/docs/start-at-login).

## See what usagebar is doing

Two [command-line flags](/docs/command-line) help:

```sh
# one read through the real credential path, printed as JSON (works while the app runs)
~/Applications/usagebar.app/Contents/MacOS/usagebar --once

# run with a log of activity, reads and bar updates (quit the menu bar copy first)
~/Applications/usagebar.app/Contents/MacOS/usagebar --verbose
```

Neither prints tokens. `--once` prints the config folder and Keychain item name it used, then the numbers.
