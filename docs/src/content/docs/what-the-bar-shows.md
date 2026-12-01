---
title: What the bar shows
description: The two numbers in the menu bar for each plan, the two menu bar styles, and everything in the dropdown menu.
order: 2
category: Get started
---

usagebar shows the same numbers as Claude Code's `/usage`, always as **% left**, never % used.

## The two numbers

The menu bar always shows exactly two numbers. Which two depends on your plan:

| Your plan | Top / first | Bottom / second |
| --- | --- | --- |
| Has a Fable weekly limit (Max) | Weekly (all models) | Weekly Fable |
| Anything else (Pro) | 5-hour session | Weekly |

usagebar decides this from what your account's usage reports, not from a setting: if a Weekly Fable limit is reported, you get Weekly and Weekly Fable.

Hover over the item for a tooltip that spells out each window's full name and % left.

## Menu bar styles

Choose under **Configure → Menu Bar Style** in usagebar's menu. The choice is remembered.

- **Fill Bars** (the default): two tiny stacked bars that fill with what's left. The top bar is the first number, the bottom bar the second. The bars follow the menu bar's light or dark tint like the system icons do.
- **Percent Left**: the numbers as text, with a short label each, such as `W 82%  F 80%` on Max or `5h 63%  W 39%` on Pro.

A dash (`–`) stands in for a number usagebar doesn't have yet.

### When the item dims

If the numbers shown are more than 30 minutes old, the menu bar item dims. That happens when usagebar can't get fresh numbers, for example while it waits out a rate limit or while Claude Code's sign-in needs attention. The menu says why. See [Troubleshooting](/docs/troubleshooting).

## The menu

Click the item for the full picture:

- **Every reported window.** The 5-hour session, Weekly, Weekly Fable and any other model windows your account reports, each with its % left, a coloured bar and when it resets (a countdown plus the local time). A window your plan doesn't enforce is left out.
- **Bar colours.** Green normally, yellow below 25% left, red below 10% left.
- **A problem line**, only when something is wrong, such as a rate limit or a sign-in that needs attention. It explains why the numbers are stale or Refresh Now is greyed out. See [Troubleshooting](/docs/troubleshooting).
- **Refresh Now** (⌘R). Reads right away, unless the endpoint has asked usagebar to wait; then it is greyed out until the wait is over. Hover over it to see how old the numbers are and where they came from: `usage endpoint` (usagebar read them) or `Claude Code cache` (Claude Code read them and usagebar picked them up). See [How freshness works](/docs/freshness).
- **Configure**, a submenu with:
  - **Menu Bar Style**: Fill Bars or Percent Left.
  - **Start at Login.** See [Start at Login](/docs/start-at-login).
  - **Claude config:** the Claude Code config folder in use, usually `~/.claude`. See [Which Claude config folder](/docs/on-your-mac#which-claude-config-folder).
- **Quit usagebar** (⌘Q).
