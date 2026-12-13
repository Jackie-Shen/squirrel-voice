# Agent notes

- Full build: `make release` (needs the Xcode license accepted: `sudo xcodebuild -license`).
- Quick typecheck without xcodebuild (works even before the license is accepted; FluidAudio's prebuilt module
  may not match the compiler, so stub `VoiceNativeSpeakerFilter` with a file that has the same API):
  ```
  TC=/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin
  SDK=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
  $TC/swiftc -typecheck -swift-version 5 -enable-bare-slash-regex -sdk $SDK -target arm64-apple-macos26.0 \
    -import-objc-header sources/Squirrel-Bridging-Header.h -Xcc -Ilibrime/src -Xcc -Ilibrime/include \
    -F Frameworks $(ls sources/*.swift | grep -v SpeakerFilter) /path/to/SpeakerStub.swift
  ```
- `python3`/`xcrun` are Xcode shims and fail until the license is accepted; call the toolchain binaries directly.
