# Pointer80

macOS menu-bar app for the Q80 USB presenter receiver (ZY RMC, USB ID 25A7:1048, [Amazon link](https://www.amazon.com/dp/B07XHLPDVB?lv=shuf&channelId=600&ref_=pe_153780060_1227138240&plpRedirect=mhFallback&th=1)). Tap the Q80 mouse button to left-click, hold and move to steer the cursor, and release to hide the pointer.

**Download** [Pointer80 1.1.5 for Mac](../../releases/download/v1.1.5/Pointer80-1.1.5.dmg). Requires macOS 13 or later (Apple silicon or Intel).

## Install
1. Drag Pointer80 to Applications.
2. Plug in your Q80 USB receiver and open Pointer80 from Applications.
   This build is ad hoc signed and has not been notarized by Apple.
   If macOS shows an unidentified-developer or notarization warning,
   follow Apple's instructions for an app you trust:
   https://support.apple.com/en-us/102445
3. In System Settings > Privacy & Security > Accessibility, enable
   Pointer80. If it is missing, click + and add it from Applications.
4. Quit Pointer80 from its menu-bar item and open it again from
   Applications after changing permissions. The menu says P80 when the
   receiver is active; P80! shows what still needs attention.
5. If asked for Input Monitoring, enable Pointer80 under System Settings
   > Privacy & Security > Input Monitoring, then quit and reopen it.
   Do the same if the Q80 works but the cursor stays visible on release.

After upgrading, if macOS still asks for Accessibility access, remove the old Pointer80 entry and add the installed app again. Quit and reopen Pointer80 after granting access.

## Use the Q80 mouse button
- Tap the Q80 mouse button without moving to left-click at the current cursor location.
- Hold the button for 300 milliseconds or move the remote while holding it to restore the last Q80 cursor position. If that position is off-screen or within 24 points of a display edge, the cursor moves to the center of the display.
- Release after moving to hide the cursor. Move your trackpad or another mouse to bring it back.


## Open at login
In System Settings > General > Login Items (or Login Items & Extensions),
click + under Open at Login and select Pointer80 from Applications.

## Build from source

Requires the Xcode command line tools (`xcode-select --install`). From the repository root:

```bash
mkdir -p build/Pointer80.app/Contents/MacOS
swiftc -O -target arm64-apple-macos13 Source/Pointer80.swift -o build/arm64
swiftc -O -target x86_64-apple-macos13 Source/Pointer80.swift -o build/x86_64
lipo -create build/arm64 build/x86_64 -output build/Pointer80.app/Contents/MacOS/Pointer80
cp Source/Info.plist build/Pointer80.app/Contents/
codesign --force --sign - build/Pointer80.app
```

`scripts/install.sh` and `scripts/uninstall.sh` install the app to `~/Applications` with a per-user login item (the script expects `Pointer80.app` next to it).
