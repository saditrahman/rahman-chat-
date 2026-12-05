# Rahman Chat

An invite-only, self-hosted web app for a circle of four or five people. It includes direct and group messages, video calls, browser-recorded voice messages, stickers, built-in GIFs, file sharing, opt-in location sharing, and 24-hour story cards.

## Run it locally

Use Node.js 22 or later.

```sh
npm ci
npm run demo
```

Open http://localhost:3000. Demo mode prints a new invitation code for each fictional account and keeps data in memory until it shuts down. Open independent browser profiles to test conversations. For each one, open:

```text
http://localhost:3000/#invite=CODE&email=alex%40example.com
```

Use the associated demo email and a password of at least 12 characters.

## Set up your private circle

1. Copy `.env.example` to `.env`. Set `MONGODB_URI` and `APP_ORIGIN`, for example `https://chat.example.com`. Keep `.env` private.
2. Run `npm ci` and `npm start` on your host. The Node process binds to loopback. Use a single trusted HTTPS reverse proxy on that host. For example, a Caddy site block can forward requests with `reverse_proxy 127.0.0.1:3000`. Use the same origin and port settings for the invitation command. Keep the database network access limited to your application.
3. Provision each member from the server terminal:

   ```sh
   npm run invite -- someone@example.com "Display Name"
   ```

4. Send the member their invitation through a trusted private channel. Build the activation link as `https://chat.example.com/#invite=CODE&email=someone%40example.com`. The code appears in the URL fragment and is consumed when the member sets their password. Subsequent visits use the standard login screen. Only provision the people you want in the circle.
5. For video calls across different networks, fill in `TWILIO_ACCOUNT_SID` and `TWILIO_AUTH_TOKEN`. The server requests short-lived ICE credentials from [Twilio Network Traversal Service](https://www.twilio.com/docs/stun-turn/api). Without those credentials browsers try direct connectivity with local ICE candidates. MongoDB and Twilio credentials in the sample configuration are blank.

## Using the app

- The people directory contains invited members. Once they activate, you can send them encrypted content.
- Create a group from **New conversation**. A group can include you and up to four other members.
- Attachments are limited to 3.5 MB and voice recordings to two minutes. The sticker and GIF picker uses bundled assets, so it makes no requests to third-party media services.
- Location sends one snapshot to the selected conversation. Tapping a shared location opens OpenStreetMap and sends the coordinates to that map provider.
- Stories support a photo, text, or both. They’re shared with everyone who has activated their invitation at posting time. The app hides them after 24 hours and MongoDB removes expired records through its TTL index. Authors can delete a story sooner.
- Signed-in sessions last up to 30 days. Settings lets you change your picture, display name, bio, and password. Changing your password invalidates other sessions. A new device can restore keys using the current password.

## Security model

Browsers encrypt message bodies, files, voice, coordinates, stories, and WebRTC signaling before sending them to the server. Each payload uses a fresh AES-256-GCM content key, wrapped separately for each recipient using RSA-OAEP with SHA-256. ECDSA P-256 signs each envelope and binds it to its conversation or signaling context. The browser keeps a password-encrypted recovery copy of its private keys on the server. Login and vault derivation use distinct PBKDF2 domains, and the server protects the login verifier with scrypt. Signed-in browsers store non-exportable private keys in IndexedDB and use an HTTP-only session cookie.

Call media uses DTLS-SRTP through [WebRTC peer connections](https://www.w3.org/TR/webrtc/). Group calls form a small peer mesh. Twilio, when configured, can relay encrypted traffic and handle network metadata. Camera and microphone permissions are granted by the browser. Keep the app open for incoming calls.

The server sees account details, profile pictures, membership, recipient lists, timestamps, and payload sizes. These protections rely on trusted browser code, a trusted deployment origin, and legitimate recipient keys. The app pins keys per browser on first use. Open a member in the conversation details and compare safety fingerprints through an independent channel before exchanging sensitive material. Browsers with cleared site data or new browser profiles establish trust again. Static account encryption keys provide no forward secrecy for archived messages if a private key is compromised. The app has no independent security audit. Use strong, unique passwords. There is no password-reset flow for an old vault if the password is lost.

## Verification

Run syntax checks with `npm run check`. Demo mode can exercise the interfaces and encryption before provisioning services. The app was exercised with five fictional members in Chrome, including a direct call and a three-person group call using simulated devices. MongoDB persistence was checked after an application restart using a local HTTPS proxy. Verify Twilio-assisted calls across the members’ actual networks after adding your credentials.

Interface icons are from [Lucide](https://lucide.dev/). The three animated GIFs are bundled locally.
