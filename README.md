# Unshiftee

Unshiftee is a tiny native macOS menu-bar app for one deliberately narrow job:

- Remove the visible `Shiftee Desktop` login item on a configurable schedule, or turn scheduled checks off.
- Terminate the running Shiftee app with `Control–Option–Command–S`.
- Run an on-demand check or terminate Shiftee from the menu-bar icon.

The app icon is a tired-but-determined software engineer returning to the laptop while an alarm clock tries to close it. The original artwork is preserved at `Resources/AppIcon.png`; the revised artwork is at `Resources/AppIcon-left-hand-v8.png`, and the application bundle uses the derived multi-resolution `Resources/AppIcon.icns`.

It has no third-party dependencies and does not use Accessibility or Input Monitoring permissions. macOS will ask for Automation permission because removing another app's login item goes through System Events.

## Build and run

Requirements: macOS 13 or newer and the Xcode command-line tools.

```shell
make app
open dist/Unshiftee.app
```

To install it for your user:

```shell
make install
open "$HOME/Applications/Unshiftee.app"
```

Open the eye-with-a-slash icon in the menu bar and enable **Launch at Login** if you want Unshiftee to start with your Mac. The setting is opt-in.

The **Automatic Checks** menu offers **Off**, **Every 5 Minutes**, **Every 15 Minutes**, **Every 30 Minutes**, and **Every Hour**. The default is **Off**, and Unshiftee saves your selection between launches. **Off** pauses the schedule; **Check Login Item Now** and the global termination shortcut remain available.

Quit from the menu or press `Command–Q` while Unshiftee's menu is active.

## Disclaimer

Unshiftee asks you to acknowledge its disclaimer before the monitor and global shortcut start. You can read it again from **Disclaimer…** in the menu-bar menu.

You remain responsible for authorization, workplace policy, overtime approval and reporting, security requirements, and applicable law. Read [DISCLAIMER.md](DISCLAIMER.md) before using or distributing the app.

## How it works

Shiftee Desktop currently restores its own `openAtLogin` setting when it launches. macOS does not provide a normal per-app deny list for that API, so Unshiftee is a small cleanup monitor rather than a permanent policy block.

The global shortcut is registered with macOS through the Carbon hot-key API. It should work while another app is frontmost, but a secure system input mode or a sufficiently aggressive screen blocker can still prevent delivery. The menu action remains available as a fallback.

## Privacy

Unshiftee does not use the network, collect data, or read keystrokes. If you choose to save an administrator password, Unshiftee stores it in your macOS Keychain and passes it to `sudo` through standard input when it needs to pause or restore management. The password is a reusable administrator credential; access to the unlocked Keychain and its access permissions matter. Use **Remove Saved Password** to delete it. Unshiftee registers only the single documented shortcut and invokes this equivalent AppleScript operation for login-item checks:

```applescript
tell application "System Events"
    if exists login item "Shiftee Desktop" then
        delete login item "Shiftee Desktop"
    end if
end tell
```

### Managed Shiftee keep-alive

On Macs with the Musinsa keep-alive script at `/Library/Management/musinsa/shiftee-keepalive`, choose **Save Administrator Password…** while the screen is accessible. Unshiftee verifies your password with `sudo` and stores it in macOS Keychain. Saving the password does not create a `pause` file or affect Shiftee management.

When you choose **Terminate Shiftee Now** or use the shortcut, Unshiftee reads the saved password without a Keychain prompt and uses it to create the supported `pause` file before requesting termination. If the password or Keychain is unavailable, or authorization fails, Unshiftee leaves Shiftee running and reports the error in its menu status. It does not show a dialog during termination. An existing pause created outside Unshiftee also allows termination without using the saved password. The pause stops the companion guard from reinstalling a missing Shiftee app and remains in place after Unshiftee quits or the Mac restarts.

Choose **Restore Shiftee Management** to remove a pause created by Unshiftee. It uses the saved administrator password without a password prompt; if the password or Keychain is unavailable, or authorization fails, the app reports the error. The keep-alive agent may take five minutes or longer to notice and relaunch Shiftee. Unshiftee preserves a pre-existing or changed pause file and displays **Shiftee Management Paused Externally**; an administrator can decide whether to remove that file. Restoring management does not undo login-item removals or change Unshiftee's scheduled checks.

The installed script checks the pause file before launching Shiftee, but a launch already past that check can still race with termination. Other launch mechanisms are outside this control. If a privileged operation times out, check the management status: its child process might still create or remove the pause file. On Macs without the script, termination works as before.
