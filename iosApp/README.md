# Hikaria for iOS and iPadOS (preview)

This is a native SwiftUI client for the Hikaria Bridge protocol, targeting iOS/iPadOS 17 or later. The existing Android and desktop targets are unchanged. The current Kotlin shared module uses JVM-only networking, JSON and crypto libraries, so the preview implements the Bridge wire protocol on Apple platforms instead of linking that module.

## Build and download

The independent workflow is **Build iOS/iPadOS Preview** in GitHub Actions. It builds an arm64 iPhoneOS app for both iPhone and iPad. A successful preview publishes an unsigned IPA and SHA-256 checksum to an `ios-preview-*` GitHub **Pre-release**. The workflow run also retains its build artifact. These are unsigned device builds, not simulator builds and not ready for normal installation on a stock iPhone or iPad. Installation requires signing separately with an appropriate Apple identity and provisioning setup. The workflow does not use Apple credentials.

Locally on macOS, generate the Xcode project with XcodeGen:

```sh
cd iosApp
xcodegen generate --spec project.yml
```

Open `HikariaIOS.xcodeproj`, select the `HikariaIOS` scheme and an iPhone/iPad simulator, or use the versioned workflow in `../.github/workflows/build-ios.yml` for the unsigned device build.

## Smoke test on an iPhone or iPad

1. With the device on the network that can reach your Bridge, open its HTTPS health endpoint in Safari and confirm it responds before troubleshooting the app.
2. Enter the HTTPS Bridge address and its matching Ed25519 private key in Hikaria. Keep the private key on your own device; never commit it, put it into Actions variables or share it in an issue.
3. Connect to the Bridge. If the QQ session is not already online, follow the QR login flow. For a one-device setup, use the QR image in QQ's scanner if your QQ version supports selecting an image, or use a second screen to display the QR. Do not share a live login QR.
4. Verify rooms, message history and a text message to a test conversation. Check iPad landscape as well as iPhone portrait.

This is a foreground client preview, not complete platform parity. APNs and background message delivery, advanced room management, and full media/file parity are out of scope for this build. A successful CI build does not certify real-device login or connectivity to a particular Bridge deployment.

## Design reference

For the conversation-list/detail split and mobile interaction, see [Nagram-iOS’s chat-list notes](https://github.com/NextAlone/Nagram-iOS/blob/main/docs/chat-list/chat-list-controller.md) and [chat-history notes](https://github.com/NextAlone/Nagram-iOS/blob/main/docs/chat/corelist-chat-history-backend.md). The client uses original Hikaria views and Bridge protocol code; it does not incorporate Nagram or Telegram code, assets, branding, or networking.
