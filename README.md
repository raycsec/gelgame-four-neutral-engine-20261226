# Fairies

Offline SwiftUI story reader for iPhone and iPad. This temporary build repository contains the native player, an original fictional UI test and the macOS workflow. Story packages and user data stay on the device.

Open **Fairies.xcodeproj** in Xcode, select **Fairies**, select your signing team for a device build, then run. A simulator can launch with the argument `-UITestDemo` to exercise a short bilingual sample without an external pack.

The interpreter uses bounded jumps, flags, choices and media references. The file reader checks relative paths, byte counts and SHA-256 digests before activating each package. No JIT, server account, external scripting environment or web view is required.

The Actions workflow runs the core checks, produces an unsigned arm64 build, then launches the sample on available iPhone and iPad simulators. An unsigned archive must be signed before installation on a device.
