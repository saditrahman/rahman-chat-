# Rahman Chat for iOS

A native SwiftUI app for iPhone and iPad. It connects to a self-hosted API and MongoDB. The server exposes API routes and a health check, and the entire user interface runs in the iOS app.

## Open in Xcode

1. Open `ios/RahmanChat.xcodeproj`.
2. Select the **RahmanChat** scheme. Xcode downloads the pinned WebRTC package the first time.
3. Select an iPhone or iPad Simulator and press **Run**. The minimum deployment target is iOS 17.
4. To run on a physical device, select your Apple development team under **Signing & Capabilities**. Choose a different bundle identifier if the default identifier isn't available to your team.

The app connects to `https://rahman-chat-api.onrender.com` by default. For development, set the `RAHMAN_CHAT_SERVER_URL` environment variable under **Edit Scheme → Run → Arguments** in Xcode. Debug builds accept `http://localhost` in the Simulator. The Xcode project is already generated. If you edit `ios/project.yml`, regenerate it with `cd ios && xcodegen generate`.

## Local demo

Use Node.js 22 or later on the Mac.

```sh
npm ci
npm run demo
```

Run the app in Simulator with `RAHMAN_CHAT_SERVER_URL=http://localhost:3000` in the Xcode Run scheme. Choose **I have an invitation**, enter a demo email and its printed code, and set a password of at least 12 characters. Invite codes and demo data reset when the process stops. To test separate accounts at the same time, launch the app on two simulators.

## Test locally with MongoDB

Set `MONGODB_URI` in your local `.env` and set `APP_ORIGIN=http://localhost:3000`. Run `npm start` and create an invitation with the command below. In the iOS Simulator, run a Debug build with `RAHMAN_CHAT_SERVER_URL=http://localhost:3000` in the Xcode Run scheme. The API binds to loopback. Use an HTTPS origin for testing from a separate physical device.

## Host your private circle

1. Copy `.env.example` to `.env`. Set `MONGODB_URI` and `APP_ORIGIN`, for example `https://chat.example.com`. Keep `.env` private.
2. Run `npm ci` and `npm start`. Put one trusted HTTPS reverse proxy in front of the loopback listener. For example, Caddy can use `reverse_proxy 127.0.0.1:3000`.
3. Provision each of the four or five members from the server terminal. The command prints a one-time invitation code.

   ```sh
   npm run invite -- someone@example.com "Display Name"
   ```

4. Share the invited email and code through a private channel. The member enters them in the app. Once activated, they use email and password and can update their password, display name, bio, and profile picture.
5. Set `TWILIO_ACCOUNT_SID`, `TWILIO_API_KEY` (the Key SID), and `TWILIO_API_SECRET` to provide short-lived TURN credentials for calls across different networks. Direct local connectivity can work without them. See [Twilio Network Traversal Service](https://www.twilio.com/docs/stun-turn/api).

Project settings leave credentials blank. Provision the iOS backend against a fresh database. The earlier web prototype used different authentication and encryption formats and its accounts and archived messages do not migrate automatically.

## Deploy on Render

Create a Node Web Service from this repository's `main` branch. Use `npm ci` as the build command, `npm start` as the start command, and `/health` as the health check path. Render provides the port and HTTPS origin. Set `MONGODB_URI` and the Twilio variables in the service's environment settings. If Atlas restricts connections by IP, add the service's Render outbound CIDR ranges to the Atlas project access list. If you move to a different Render service, update the app's default HTTPS origin in `ChatStore.swift`.

## Using the app

- Search for members and recent chats. Groups can include up to five people total.
- The composer supports stickers, bundled GIFs, two-minute voice messages, and Files attachments up to 3.5 MB.
- Location sends one snapshot to the chosen conversation. Opening a pin in Apple Maps shares the coordinates with that app.
- Stories are photo or text cards visible to members who had activated when you posted. Stories expire after 24 hours and authors can delete their own cards.
- Direct and group calls use native WebRTC. Keep the app open to receive invitations. Cameras are available on iPhone and iPad hardware. The Simulator supports call UI and signaling, with its camera disabled.

## Security

The iOS client encrypts messages, stories, attachments, coordinates, and call signaling with fresh AES-256-GCM content keys. It uses ephemeral X25519, HKDF-SHA256, and a recipient encryption key to wrap each content key. An Ed25519 signature binds the envelope to its context. The app pins contact keys to the server and account on first use. Safety fingerprints are available in conversation details, and members can compare them through a trusted channel.

A password-encrypted recovery vault enables sign-in across devices. The app separates password derivation for login and vault keys, and the server applies scrypt to login verifiers. The app stores the active token and device identity in device-only Keychain storage. Password changes rotate the session and revoke previous tokens. The server sees profile photos, names, chat membership, delivery metadata, and encrypted payload sizes.

Calls use WebRTC DTLS-SRTP in a peer mesh and can relay encrypted media through Twilio. The app has no independent security audit. Archived messages lack forward secrecy against later compromise of a recipient’s account key. Losing a password also loses access to its recovery vault. See the [WebRTC specification](https://www.w3.org/TR/webrtc/).

## Development

Run `npm run check` for the API syntax check. Run the iOS app with the **RahmanChat** Xcode scheme. Cross-network TURN, hardware cameras, and Apple signing can be checked once the deployment details and devices are available.

### Garage photos

- [2022 LDV D90 Executive wagon](https://commons.wikimedia.org/wiki/File:2022_LDV_D90_(SV9A)_Executive_wagon_(2023-12-03).jpg) by 750h+, [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Resized, JPEG recompressed, and displayed with a crop. Used as the reference photo for the D90.
- [2022 Toyota Corolla Touring G](https://commons.wikimedia.org/wiki/File:2022_Toyota_Corolla_Touring_G.jpg) by TTTNIS, [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). Resized and JPEG recompressed.
