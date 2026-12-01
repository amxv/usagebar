# usagebar

A tiny native macOS menu bar app (AppKit, a 225 KB binary) that shows how much of your Claude Code
subscription is left.

## What it shows

The menu bar always shows two numbers, as **% left**:

- Plans with a Fable weekly limit (Max): Weekly (all models) and Weekly Fable.
- Other plans (Pro): the 5-hour session and Weekly.

By default they are drawn as two tiny stacked bars that fill with what's left (top bar = first
number; hover for the exact numbers). **Menu Bar Style** in the dropdown switches to text instead,
such as `W 82%  F 80%` (Max) or `5h 63%  W 39%` (Pro). The choice is remembered. The item dims
when the numbers are more than 30 minutes old.

The dropdown lists every reported window (5-hour, Weekly, Weekly Fable, other model windows) with
its % left, a coloured bar (yellow below 25%, red below 10%), and when it resets. It also shows when
the numbers were last updated and where they came from, any problem (such as a rate limit), plus
Refresh Now (⌘R), the Claude config dir in use, and Quit (⌘Q).

## How it gets the numbers

usagebar reads the signed-in Claude Code account's own OAuth credential and calls the same usage
endpoint Claude Code's `/usage` uses (`GET https://api.anthropic.com/api/oauth/usage`). It never
sends a model prompt, never changes Claude Code's settings, and never proxies its traffic.

To make the numbers live without polling, it combines three things:

1. **Claude Code activity as the trigger.** One FSEvents stream watches the Claude config dir.
   Claude Code appends every API response to `projects/<project>/<session>.jsonl`, so a write
   there means usage just moved. usagebar waits 1.5 s for the burst of writes to settle, then
   reads the endpoint. Nothing runs while Claude Code is idle.
2. **Claude Code's own cache for free.** Claude Code saves its own reads of the same endpoint into
   `.claude.json` (`cachedUsageUtilization`, about every 10 minutes). usagebar picks those up the
   moment the file changes, checking that they belong to the signed-in account.
3. **The endpoint as the source of truth, within its budget.** The endpoint is tightly
   rate-limited, and the budget is shared with every Claude Code session on the account.
   Measured on this machine: reads 60 s apart ran for 14 minutes without a 429; reads 20 s apart
   got 5 successes and then 429s for more than 3 minutes, some with `Retry-After: 0`; and a read
   shortly after Claude Code's own read got a 429. That works out to roughly 5 reads per 5 minutes.
   So usagebar reads at most every 75 s (leaving room for Claude Code), doubles that spacing after
   a 429 (up to 10 minutes) and narrows it again after successes, waits out `Retry-After` (5
   minutes when the header is missing or under a minute, remembered across relaunches), and
   counts Claude Code's cached reads toward the budget. It also reads on launch, on wake, when
   the menu opens (if the numbers are over a minute old), just after a window resets, and every
   15 minutes to pick up usage from claude.ai or other machines.

Result, measured: a transcript write reaches usagebar in about 0.1 s (FSEvents) and the bar
updates about 1.8 s after the write (1.5 s settle included), plus the endpoint's own 0.4 to 0.5 s,
so about 2.3 s when the last read was long enough ago. While Claude Code keeps working, the bar
updates every 75 s or so (the endpoint budget is the limit). Idle cost, measured with many Claude Code
sessions busy: about 0.05% CPU (0.06 s over 2 minutes) and a 14 MB memory footprint.

Rejected alternatives, from experiments on Claude Code 2.1.333:

- **Per-request rate-limit headers** (`anthropic-ratelimit-unified-*`, also what a status line
  script receives as `rate_limits`) only cover the 5-hour and 7-day windows, not Fable. Getting
  them also needs a status line or hook installed in your settings, or a proxy on
  `ANTHROPIC_BASE_URL`. A status line also doesn't run for SDK or `-p` sessions.
- **Session transcripts** carry token counts but no utilization.
- **Polling the endpoint faster** gets you 429s and can starve Claude Code's own `/usage`.

### Credentials and token refresh

The credential is read with `/usr/bin/security` from the login Keychain (service
`Claude Code-credentials` for `~/.claude`, `Claude Code-credentials-<sha256(dir)[:8]>` for a
custom `CLAUDE_CONFIG_DIR`), falling back to `<dir>/.credentials.json`. Using `security` means the
Keychain item's existing access list applies and no permission prompt appears.

When the access token has expired (or the endpoint says 401), usagebar refreshes it the way Claude
Code does: it takes Claude Code's own refresh lock (`<dir>/.oauth_refresh.lock`), re-reads the
credential inside the lock (a running Claude Code may already have rotated it), posts the refresh
token to `https://platform.claude.com/v1/oauth/token`, and writes the rotated tokens back,
preserving every other field. Keychain writes go through `security -i` on stdin, so secrets never
appear in process arguments, and are verified by reading them back. Tokens are never logged or
shown. If Claude Code holds the lock, usagebar skips the refresh and retries later. If the refresh
is rejected, the dropdown says to sign in again and usagebar stops using that credential until
Claude Code stores a new one.

### Which Claude config dir

In order: `--config-dir <dir>`, `CLAUDE_CONFIG_DIR`, the remembered choice, your login shell's
`CLAUDE_CONFIG_DIR` (apps opened from Finder don't inherit shell variables, so usagebar asks
`$SHELL -lic` once), otherwise `~/.claude`. A dir found from a flag, the environment or the shell is remembered. To change it:

```sh
defaults write xyz.ashray.usagebar claudeConfigDir ~/.gg/claude
```

## Build and run

Needs the Xcode command line tools (built and tested with Swift 6.2). Runs on macOS 13 or later.

```sh
./build.sh                                   # -> dist/usagebar.app (swiftc -Osize, stripped, ad-hoc signed)
open dist/usagebar.app
```

Command line flags:

```sh
usagebar --self-test Tests       # fixture checks: Max/Fable, Pro, null windows, limits[] precedence, rotation, Retry-After, default style
usagebar --once                  # one endpoint read through the real credential path, printed as JSON
usagebar --verbose               # run the menu bar app and log activity, reads and bar updates to stderr
usagebar --config-dir <dir>      # use (and remember) a specific Claude config dir
```

`Tests/credential-paths.sh dist/usagebar.app/Contents/MacOS/usagebar` exercises the token paths
(expired, revoked, Claude Code holding the lock, already rotated, refresh rejected, 429) against a
loopback mock, with a scratch config dir and a scratch Keychain item, never your real credential.

To start it at login, add `dist/usagebar.app` under System Settings → General → Login Items.
