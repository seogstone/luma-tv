# Luma TV for iPhone

A native SwiftUI and AVPlayer client for iPhone on iOS 17 or later. This project is separate from the [Fire TV download](../README.md). Use your own authorised service. The only built-in media is a short, silent test clip with fictional guide listings.

<p>
  <img src="Screenshots/Welcome.png" width="29%" alt="Luma TV connection options over the aurora" />
  <img src="Screenshots/Preview.png" width="29%" alt="Offline guide, favourite star and playing video preview" />
  <img src="Screenshots/Service.png" width="29%" alt="Compact six-row TV service pop-up over the guide" />
</p>

Captured by the UI test on an iPhone 16 Pro simulator with the offline sample.

## Run the app

Use a Mac with Xcode 16 or later and an iOS runtime compatible with your destination. The checked-in project has a shared **LumaTV** scheme and uses Apple frameworks only. No generator, paid account, service login or API secret is needed to try the sample.

1. [Download the iOS branch](https://github.com/seogstone/luma-tv/archive/refs/heads/codex/ios-native.zip) and unzip it, or clone it with the commands below.
2. Open **ios/LumaTV.xcodeproj**. Choose **LumaTV** and an iPhone Simulator, then **Product → Run**.
3. Tap **Explore sample channels**. Star a channel and open **Favourites**. Tap the channel for a preview, then tap again to expand. The list button beside a channel opens its schedule. All samples play the same local clip.

```sh
git clone --branch codex/ios-native https://github.com/seogstone/luma-tv.git
cd luma-tv/ios
open LumaTV.xcodeproj
```

### Install on your own iPhone from a Mac mini

1. In Xcode settings add your Apple Account. Connect your iPhone, unlock it, accept the pairing prompt and select the phone as the run destination.
2. Select the blue **LumaTV** project, **Targets → LumaTV → Signing & Capabilities**. Enable automatic signing and choose your Personal Team. Use a unique reverse-DNS bundle identifier, such as `com.yourname.lumatv.dev` with your own name. Keep the same identifier and team for updates. Keep these changes local.
3. After pairing, enable **Settings → Privacy & Security → Developer Mode** on the iPhone if prompted. Restart and confirm on the phone. Choose **Product → Run** in Xcode. Approve signing and device registration yourself when prompted.
4. Free Personal Team provisioning expires after seven days. Rebuild and reinstall from Xcode when it expires. To update, use the same signing identity and identifier on the newer sources.

See Apple’s [device setup and signing instructions](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices), [Developer Mode guide](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) and [Personal Team limits](https://developer.apple.com/help/account/basics/about-your-developer-account).

### Share a clean copy

Use **Service → Check for updates → Share Luma TV for iPhone**, or send someone the source link above. Each person can run the sample on a Mac or sign a copy with their own Apple Account. Sharing the project includes no profiles or credentials. Never send an account password, TV login, profile code, provisioning profile or Keychain contents with it.

For an install link that testers can use directly from an iPhone, a maintainer with an existing Apple Developer Program team can create an App Store Connect app record, set its team and bundle ID, increment the build number, and use **Product → Archive → Distribute App → App Store Connect** in a supported Xcode version. Supply beta review information, complete any required beta review and invite a tester group via [TestFlight](https://developer.apple.com/testflight/). This project performs no enrolment, registration, TestFlight upload or store submission.

## Use an existing Luma profile

1. An invited household member obtains a six-digit code from [Luma Profiles](https://luma.grwst.one).
2. Choose **Link a profile** on the iPhone, or open **Service → Profiles**. Enter the code. Compare both displayed words with the approver’s screen and approve only if they match. If using Safari on the same phone, return to the app after approval.
3. The app loads the service assigned to that viewer. Use **Service → Profiles** to switch, add or unlink viewers. **Refresh channels** reloads the selected viewer and catalogue. **Customise** controls the accent, hidden categories and inline preview. Changes made to these settings or favourites on a linked profile sync to that viewer’s other devices.

The iPhone client follows the [v0.2.6](https://github.com/seogstone/luma-tv/releases/tag/v0.2.6) profile protocol. The observed login flow is code and approval. No portable profile file or profile deep link was found. Compatibility was tested with synthetic replies. A real invited household must confirm end-to-end approval and provider compatibility.

### Direct services and playback

- Local **Xtream** login accepts a server base URL, username and password. The client loads live categories and streams via `player_api.php` and requests HLS. It can fall back to an M3U Plus export via `get.php`. A local **M3U** login takes a playlist URL.
- An explicit XMLTV URL takes precedence. The app recognises same-origin playlist guide URLs and defaults to `xmltv.php` for Xtream. Listings appear in the phone’s time zone. Missing listings do not block playback. XMLTV must be plain XML after HTTP content decoding.
- Use HTTPS addresses with valid certificates. Cleartext HTTP, redirects to another server or port for catalogue requests, loopback and private IP literals are unsupported. Ask your provider for a secure final address. A linked assignment containing an HTTP guide or login must be updated in Luma Profiles. Stream support depends on AVPlayer and the device. Some Android codecs, raw transport streams and provider-specific headers will not work.
- Import limits include 30,000 channels, 16 MiB M3U input, 32 MB Xtream input, 64 MB XMLTV and 250,000 programmes. The iPhone app uses the original station-family convention to share favourites across resolutions. Provider naming changes can affect matches.
- This is an independent iPhone implementation based on the public releases. The repository contained no Android source. The [v0.2.2 APK](https://github.com/seogstone/luma-tv/releases/tag/v0.2.2) supplied the Luma mark, icon, aurora artwork, palette and compact six-row service dialog reference. Touch controls and iPhone updates replace remote-control and APK-install actions. TV-only layout preferences, team recommendations, quality probing, external logo directories and Android self-updates are outside this build.

### Data and privacy

The iOS Keychain stores local logins, the installation ID, per-viewer grants and preferences on this phone only, accessible while unlocked. Linked service credentials are fetched when needed and omitted from saved grants. Session history and listings stay in memory. Sign out or unlink before giving the phone away. If unlinking fails, removing a grant locally does not revoke its server approval. Revoke it in Luma Profiles.

Profile requests use HTTPS JSON POST to `luma.grwst.one/api/tv` with no redirects. Linking sends a random installation identifier, the device label “iPhone” and the entered code. The client polls an expiring ticket and syncs approved viewer settings using a token and revision. The service receives its own login directly. Authenticated playlist, guide and media requests can contain credentials in URLs. Trust your provider, including the stream and CDN destinations it supplies. The app loads same-origin provider logos on demand, has no analytics and never intentionally logs service URLs. Do not share unredacted network traces or screenshots.

## Build and test

From this directory on macOS, run `./verify.sh` or use **Product → Test** in Xcode. The script runs both builds and selects an available iPhone Simulator. Use `./verify.sh build` or `./verify.sh test` separately as needed. View the resulting XCTest bundle and screenshots in `build/`. For portable non-UI tests use `swift test` from this directory. Only the Linux test target needs Apple’s Swift Crypto package.

The [iOS workflow](../.github/workflows/ios.yml) runs on standard GitHub-hosted macOS runners for this public repository. Download the development artifact from a successful [Actions run](https://github.com/seogstone/luma-tv/actions) while it is retained and unzip it. The two inner archives serve different purposes.

| File | Intended use |
| --- | --- |
| `LumaTV-simulator.zip` | Unzip, boot an iPhone Simulator on a Mac and drag in `LumaTV.app`, or run `xcrun simctl install booted LumaTV.app` and `xcrun simctl launch booted tv.luma.player.ios`. |
| `LumaTV-unsigned-device.zip` | Unsigned iPhone build for development verification only. It cannot be installed directly and is not a signed IPA. Use the Xcode signing steps above for a physical phone. |

The workflow has read-only repository access and never creates a release or moves Android tags. Unit tests use reserved domains, local media and stubbed HTTP responses. The UI test runs the actual app with isolated in-memory preferences and the offline sample.
