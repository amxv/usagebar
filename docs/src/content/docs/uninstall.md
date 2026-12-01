---
title: Uninstall
description: Remove usagebar and its preferences. Claude Code's credential and files stay as they are.
order: 8
category: Reference
---

1. In usagebar's menu, turn off **Configure → Start at Login**, then choose **Quit usagebar**.
2. Delete the app and its preferences:

   ```sh
   rm -rf ~/Applications/usagebar.app
   defaults delete xyz.ashray.usagebar
   ```

   If you installed it somewhere else with `USAGEBAR_INSTALL_DIR`, delete it from there.

usagebar keeps nothing else. Claude Code's credential and files stay exactly as they are, so Claude Code keeps working and stays signed in.
