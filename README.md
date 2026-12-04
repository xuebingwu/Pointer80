# Pointer80

macOS menu-bar app for the Q80 USB presenter receiver (ZY RMC, USB ID 25A7:1048). Tap the Q80 mouse button to left-click, hold and move to steer the cursor, and release to hide the pointer.

**Download:** [Pointer80-1.1.2.dmg](../../releases/latest) from Releases. Requires macOS 13 or later (Apple silicon or Intel).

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

## Use the Q80 mouse button
Tap without moving to left-click. Hold and move the remote to steer.
Release after moving to hide the pointer. Press the Q80 mouse button
again or move your Mac trackpad or another mouse to bring it back.

## Open at login
In System Settings > General > Login Items (or Login Items & Extensions),
click + under Open at Login and select Pointer80 from Applications.

## If you already use Pointer80 or Q80Hold
Keep one installed copy and one login entry. Quit an older copy before
opening a replacement. If Accessibility still refers to an older build,
remove that entry, add the installed copy again, then quit and reopen it.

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

`scripts/install.sh` and `scripts/uninstall.sh` install the app to `~/Applications` with a per-user login item (the script expects `Pointer80.app` next to it). `Source/` currently holds the 1.1.1 source; its `Info.plist` still says 1.1.1.
