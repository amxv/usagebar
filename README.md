# usagebar

A tiny native macOS menu bar app (AppKit, under 300 KB) that shows how much of your Claude Code
subscription is left.

usagebar is an unofficial tool, not made by or affiliated with Anthropic. It reads the same usage
numbers Claude Code's `/usage` shows, through an endpoint that is not publicly documented and may
change without notice.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/amxv/usagebar/main/install.sh | bash
```

The script downloads the latest release for your Mac's CPU (Apple silicon or Intel) and its SHA-256
checksum from GitHub Releases, stops if the checksum does not match, installs `usagebar.app` into
`~/Applications` and opens it. Run it again to update. Options: `USAGEBAR_VERSION=0.2.0` for a
specific release, `USAGEBAR_INSTALL_DIR=<dir>` for another folder, `USAGEBAR_NO_LAUNCH=1` to not
open it.

To install by hand, download `usagebar-<version>-macos-<arm64|x86_64>.tar.gz` and its `.sha256` from
the [releases page](https://github.com/amxv/usagebar/releases), check it with
`shasum -a 256 -c usagebar-*.tar.gz.sha256`, and `tar -xzf` it into `~/Applications`.

The app is ad-hoc signed, not notarized (there is no Apple Developer ID behind it). Files fetched
with `curl` are not quarantined, so the script's install opens normally. If you download the archive
with a browser instead, macOS blocks the first launch; allow it under System Settings → Privacy &
Security → Open Anyway, or build it from source.

Needs macOS 13 or later and Claude Code signed in with a Claude subscription (Pro or Max). The Intel
build is cross-compiled and has not been tested on an Intel Mac.

Turn on **Start at Login** in usagebar's menu to have it start with your Mac. The setting lives in
macOS (System Settings → General → Login Items), not in usagebar.

## What it shows

The menu bar always shows two numbers, as **% left**:

- Plans with a Fable weekly limit (Max): Weekly (all models) and Weekly Fable.
- Other plans (Pro): the 5-hour session and Weekly.

By default they are drawn as two tiny stacked bars that fill with what's left (top bar = first
number; hover for the exact numbers). **Menu Bar Style** in the menu switches to text instead, such
as `W 82%  F 80%` (Max) or `5h 63%  W 39%` (Pro). The item dims when the numbers are more than 30
minutes old.

The menu lists every reported window (5-hour, Weekly, Weekly Fable, other model windows) with its
% left, a coloured bar (yellow below 25%, red below 10%) and when it resets. It also shows when the
numbers were last updated and where they came from, any problem (such as a rate limit), Refresh Now
(⌘R), Start at Login, the Claude config dir in use, and Quit (⌘Q).

## What it reads and writes

usagebar uses the signed-in Claude Code account's own OAuth credential. It never sends a model
prompt, never changes Claude Code's settings and never proxies its traffic.

Reads:

- Claude Code's credential: the login Keychain item `Claude Code-credentials` (or
  `Claude Code-credentials-<sha256(dir)[:8]>` for a custom config dir), read with
  `/usr/bin/security`, so the item's existing access list applies and no prompt appears; or
  `<config dir>/.credentials.json` when the Keychain has no item.
- `~/.claude.json` (`<config dir>/.claude.json` for a custom dir), for usage Claude Code already
  fetched.
- File change events in the config dir (no file contents), as the signal that Claude Code is busy.

Sends:

- `GET https://api.anthropic.com/api/oauth/usage` with the access token.
- Only when the token has expired and the refresh is safe (below):
  `POST https://platform.claude.com/v1/oauth/token` with the refresh token and Claude Code's OAuth
  client ID.

Writes:

- Claude Code's credential, only after a refresh: the same Keychain item or file it came from, with
  the new tokens and every other field kept.
- While refreshing, Claude Code's own lock directories: `<config dir>/.oauth_refresh.lock`,
  `<config dir>/.storage-write.lock` and the older `<config dir>.lock`.
- Its own preferences (`defaults read xyz.ashray.usagebar`): menu bar style, a remembered
  `--config-dir`, and the end of a rate-limit backoff.

Tokens are never logged, printed or shown, and never appear in process arguments (Keychain writes
go through `security -i` on stdin).

### Token refresh, and why it can't sign you out

A refresh token can be used once: after the POST, the one stored is dead, so a refresh that can't
save its result signs Claude Code out. usagebar therefore only refreshes when it can show the save
will work, and otherwise stays read-only:

- It holds Claude Code's refresh lock and its credential store's write lock for the whole refresh,
  and re-reads the credential inside them (a running Claude Code usually refreshes first; then
  usagebar just uses the new token).
- It refreshes only a credential it can write back exactly as Claude Code would: not split across
  Keychain overflow items, small enough (even with longer tokens) for one `security -i` command
  line, not a symlinked file, and unchanged by a round trip through its encoder.
- Before the POST it writes the unchanged credential back and reads it back byte for byte, which
  proves the Keychain is unlocked and accepts writes.
- It saves only if the stored refresh token is still the one it posted, so a credential Claude Code
  stored meanwhile always wins. If the save still fails, the new tokens stay in memory and the save
  is retried on every read.

When any check fails (Keychain locked, credential too large, custom OAuth server, and so on)
usagebar sends nothing, keeps showing the last numbers (dimmed once they are 30 minutes old) and
says it is waiting for Claude Code to refresh its sign-in. Using `claude` once does that.

### Which Claude config dir

In order: `--config-dir <dir>` (remembered), `CLAUDE_CONFIG_DIR`, a remembered `--config-dir`, then
your login shell's `CLAUDE_CONFIG_DIR` (apps opened from Finder don't inherit shell variables, so
on each launch usagebar runs `$SHELL -lc` and, if that has nothing, `$SHELL -lic`, and only reads
the variables back; the answer is not stored), otherwise `~/.claude`. `CLAUDE_SECURESTORAGE_CONFIG_DIR`
and `CLAUDE_CODE_CUSTOM_OAUTH_URL` are honoured the way Claude Code honours them (with a custom
OAuth server usagebar never refreshes). The menu shows the dir in use. To pin one:

```sh
open ~/Applications/usagebar.app --args --config-dir ~/my-claude-config   # remembered
defaults delete xyz.ashray.usagebar claudeConfigDir                       # forget it
```

## How it stays live without polling

1. **Claude Code activity as the trigger.** One FSEvents stream watches the config dir. Claude Code
   appends every API response to `projects/<project>/<session>.jsonl`, so a write there means usage
   just moved. usagebar waits 1.5 s for the burst of writes to settle, then reads the endpoint.
   Nothing runs while Claude Code is idle.
2. **Claude Code's own cache for free.** Claude Code saves its own reads of the same endpoint into
   `.claude.json` (`cachedUsageUtilization`). usagebar picks those up when the file changes,
   checking that they belong to the signed-in account.
3. **The endpoint, within its budget.** The endpoint is tightly rate-limited, and the budget is
   shared with every Claude Code session on the account. Observed by the author in December 2026
   (not a documented limit): reads 60 s apart ran for 14 minutes without a 429; reads 20 s apart got
   5 successes and then 429s for more than 3 minutes, some with `Retry-After: 0`. That is roughly
   5 reads per 5 minutes. So usagebar reads at most every 75 s, doubles that spacing after a 429 (up
   to 10 minutes) and narrows it after successes, waits out `Retry-After` (5 minutes when missing or
   under a minute, remembered across relaunches), and counts Claude Code's cached reads toward the
   budget. It also reads on launch, on wake, when the menu opens (if the numbers are over a minute
   old), just after a window resets, and every 15 minutes to pick up usage from claude.ai or other
   machines.

Measured on the author's Mac with Claude Code 2.1.333: the bar updates about 2.3 s after a
transcript write when the last read was long enough ago, and every 75 s or so while Claude Code
keeps working. Idle cost was about 0.05% CPU and a 14 MB memory footprint.

Alternatives that were tried and rejected: per-request rate-limit headers only cover the 5-hour and
7-day windows (not Fable) and need a status line, hook or proxy installed; session transcripts carry
token counts but no utilization; polling faster gets 429s and can starve Claude Code's own `/usage`.

## Build from source

Needs the Xcode command line tools (built with Swift 6.2). No dependencies.

```sh
git clone https://github.com/amxv/usagebar && cd usagebar
./build.sh                    # -> dist/usagebar.app (swiftc -Osize, stripped, ad-hoc signed)
open dist/usagebar.app        # or copy it into ~/Applications first
```

`ARCH=x86_64 ./build.sh` cross-builds for Intel. `scripts/release-assets.sh` builds both release
archives and their checksums from a clean checkout.

Command line flags:

```sh
usagebar --self-test Tests       # fixture and rule checks: parser, rotation, refresh safety, config dirs, Retry-After, Start at Login
usagebar --once                  # one endpoint read through the real credential path, printed as JSON
usagebar --verbose               # run the menu bar app and log activity, reads and bar updates to stderr
usagebar --config-dir <dir>      # use (and remember) a specific Claude config dir
```

`./build.sh --test` makes a separate test build (`.build/test/usagebar.app`, its own bundle ID) in
which loopback test hooks are compiled in; release builds don't contain them. With it,
`Tests/credential-paths.sh` drives every token path (expired, revoked, locks held, rejected, 429,
403, too large for `security -i`, Keychain overflow, refused or failed writes, a locked Keychain,
file credentials, symlinks, missing dir, custom dir spellings) against a loopback mock with scratch
config dirs and scratch Keychain items, never your real credential.

## Uninstall

1. Turn off **Start at Login** in usagebar's menu, then choose **Quit usagebar**.
2. Delete the app and its preferences:

```sh
rm -rf ~/Applications/usagebar.app
defaults delete xyz.ashray.usagebar
```

usagebar keeps nothing else; Claude Code's credential and files stay as they are.

## Documentation

The documentation site and landing page live in [`docs/`](docs/) (Astro with ZueDocs, built with
Bun). The guides themselves are Markdown files in [`docs/src/content/docs/`](docs/src/content/docs/).
To preview the site locally:

```sh
cd docs && bun install && bun run dev
```

## License

Apache License 2.0, see [LICENSE](LICENSE).
