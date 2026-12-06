# Osmium for iOS

The iPhone and iPad controller uses the same Flutter app as Android. It requires iOS 15 or later. The native engine uses VideoToolbox and the shared Osmium transport.

On macOS with Xcode, Flutter 3.47.9, CocoaPods, and CMake 3.22 or later, run from the repository root:

```sh
git submodule update --init --recursive
cd mobile
flutter pub get --enforce-lockfile
flutter build ios --release --no-codesign
```

For device testing, open `mobile/ios/Runner.xcworkspace`, select a development team in Signing & Capabilities, and run on an iPhone or iPad. Verify sign-in, QR scanning, direct and relay sessions, clipboard and Files, extended display, mouse capture, gamepad input and rumble, and microphone passthrough.

Received session files appear in `Files → On My iPhone/iPad → Osmium → OsmiumReceived`. The update checker queries `/api/update?platform=ios` on the configured server and compares its `versionCode` with the installed build number. When the server publishes an IPA URL, the app opens it for download. An unsigned IPA requires signing before installation.
