---
title: Start at Login
description: Have usagebar open when you log in. The setting lives in macOS, not in usagebar.
order: 3
category: Get started
---

In usagebar's menu, choose **Configure → Start at Login**. A check mark shows it is on; choose it again to turn it off.

usagebar registers itself with macOS as a login item for the app bundle where it is installed. It does not keep this setting itself and installs no helper or launch agent, so you can also see and change it in **System Settings → General → Login Items**.

## If macOS asks for approval

Sometimes macOS wants you to approve a new login item. Then the menu reads **Start at Login (allow in System Settings…)** with a dash instead of a check mark, and choosing it opens Login Items in System Settings. Turn usagebar on there.

If macOS refuses the change, usagebar shows a "Could not change Start at Login" alert with the reason from macOS.

## Before you delete the app

Turn **Start at Login** off first, then quit. See [Uninstall](/docs/uninstall).
