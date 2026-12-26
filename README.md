# usagebar

A tiny native macOS menu bar app (AppKit, under 300 KB) that shows how much of your Claude Code
subscription is left.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/readme/menubar-dark.png">
    <img src=".github/readme/menubar-light.png" width="292" alt="usagebar's two fill bars in the macOS menu bar, with its menu open showing Weekly 82% left and Weekly Fable 80% left">
  </picture>
</p>

**Docs: https://usagebar.ashray.xyz**

```sh
curl -fsSL https://usagebar.ashray.xyz/install.sh | bash
```

The script verifies the release checksum and usagebar's signing certificate, installs `usagebar.app` into `~/Applications` and opens
it. Run it again to update. Needs an Apple silicon Mac on macOS 13+ and Claude Code signed in
with a Pro or Max plan.
Other install options: [Install](https://usagebar.ashray.xyz/docs/install).

## What it shows

Two numbers, as % left, drawn as two tiny bars (or as text, via **Configure → Menu Bar Style**):

- Max plans: Weekly and Weekly Fable.
- Pro plans: the 5-hour session and Weekly.

The menu lists every usage window with its reset time, plus Refresh Now, a Configure submenu
(Menu Bar Style, Start at Login, the Claude config folder) and Quit.

## How it works

usagebar reuses Claude Code's own sign-in and reads the same numbers `/usage` shows. It refreshes
about 1.5 s after Claude Code activity, within the usage endpoint's tight rate limit, and picks up
reads Claude Code already made. It never sends a model prompt or changes Claude Code's settings.
When the token has expired it refreshes it only if it can prove the save will succeed, so it
can't sign you out. Details: [How freshness works](https://usagebar.ashray.xyz/docs/freshness) and
[What it reads and writes](https://usagebar.ashray.xyz/docs/on-your-mac).

usagebar is unofficial and not affiliated with Anthropic. The usage endpoint is not publicly
documented and may change.

## Build from source

```sh
./build.sh                    # -> dist/usagebar.app (swiftc -Osize, ad-hoc signed)
usagebar --self-test Tests    # fixture and rule checks
Tests/installer.sh            # install, update and refused downloads, in a throwaway home
```

## Release

Set both bundle versions in `Info.plist` and the version in `docs/src/data/docs.ts`, add a section to
`CHANGELOG.md`, then push the commit and its `vX.Y.Z` tag. GitHub Actions runs
`scripts/release-mac.sh`, which builds, signs, tests and publishes. If no Mac runner starts, run
`scripts/release-mac.sh X.Y.Z` on a Mac that has the key. Deploy `docs/` when the installer or docs change.

Every release is signed with the one certificate in `signing/`. Its key is the
`MACOS_SIGNING_KEY_BASE64` Actions secret and the Keychain item `amxv/usagebar release signing key`.
Never replace either: macOS would treat usagebar as a new app and installed copies would refuse the update.

The docs site lives in [`docs/`](docs/) (Astro + ZueDocs): `cd docs && bun install && bun run dev`.

## License

Apache License 2.0, see [LICENSE](LICENSE).
