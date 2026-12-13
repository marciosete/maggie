# Maggie Mobile: setting it up

Maggie Mobile puts Maggie's sidebar and sessions on your iPhone or iPad. The Mac does all
the work; the phone is a window onto it. This guide is the part only you can do: the
Apple account, the push key, Tailscale, and installing both halves.

## What you need

- **The Mac that runs Maggie**, left on (a Mac mini, or a MacBook kept awake).
- **An Apple Developer Program membership** (paid, yearly). Needed to install the app
  from TestFlight and to send push notifications. Without it you can still run the app
  in the iOS Simulator, or put it on your own device from Xcode for 7 days at a time.
- **Tailscale** on the Mac and on each phone or iPad. Tailscale joins your devices into
  a private network that works from anywhere: home Wi-Fi, office, or 4G/5G. Maggie
  talks to the phone over it; nothing goes through a server of ours.

## 1. Keep the Mac awake

Maggie can't answer the phone while the Mac sleeps.

- Turn on Maggie's Caffeine (View menu), or
- for a MacBook used with the lid closed: `sudo pmset -a disablesleep 1`
  (undo with `sudo pmset -a disablesleep 0`).

## 2. Tailscale on both sides

1. Install Tailscale on the Mac (tailscale.com or the Mac App Store) and sign in.
2. Install Tailscale on the phone or iPad and sign in with the same account.
3. On the Mac, note its Tailscale name in the Tailscale menu, such as
   `macmini.tail1234.ts.net`. Maggie finds it by itself and puts it in the pairing QR
   code; Settings › Mobile shows it under Address.
4. Optional: turn on Tailnet Lock in the Tailscale admin console, so a new device can't
   join your network without one of yours approving it.

## 3. Install Maggie on the Mac

Install Maggie as the [README](../README.md#install) says, or from this repository with
`fork/install.sh`. The mobile companion is built in.

In Maggie, open **Settings › Mobile** and turn on **Allow Maggie Mobile to connect**.
The status line says "Listening on port 7788". The first time, Maggie makes its own
certificate (the "Certificate" line); phones check it every time they connect, so no
other computer can pretend to be your Mac.

## 4. Install the app on the phone

### With TestFlight (needs the developer membership)

1. In App Store Connect, create an app with the bundle ID `com.marciosete.maggie.mobile`
   (or change `PRODUCT_BUNDLE_IDENTIFIER` in `MaggieMobile` to one of yours).
2. Create an App Store Connect API key (Users and Access › Integrations), download its
   `.p8`, and note the key ID and issuer ID.
3. On the Mac, from the repository:

   ```sh
   DEVELOPMENT_TEAM=<your team ID> \
   APPLE_API_KEY_ID=<key ID> APPLE_API_ISSUER_ID=<issuer ID> APPLE_API_KEY_PATH=<path to .p8> \
   mobile/scripts/archive.sh
   ```

   It builds, archives and uploads. Without the three `APPLE_API_*` variables it stops
   after the archive; you can upload that from Xcode's Organizer instead.

4. Once App Store Connect has processed the build, install it from the TestFlight app on
   the phone.

### From Xcode, for a quick try

Run `mobile/scripts/build.sh` once for the terminal engine, open
`mobile/MaggieMobile/MaggieMobile.xcodeproj`, pick your phone, set your team under
Signing & Capabilities, and Run. A free account's install lasts 7 days.

### In the Simulator

`mobile/scripts/build.sh` builds it, and `mobile/scripts/build.sh test` runs its tests.

## 5. Pair

1. On the Mac: Settings › Mobile › **Pair a Device…**. A QR code shows, with a
   six-digit code under it. It works once, for five minutes.
2. On the phone, open Maggie, tap **Pair a Mac**, and point the camera at the QR code
   (or, on the Mac, Copy Link and send it to the phone; opening it pairs too).
3. Tap **Pair**. The phone asks to show notifications; allow it if you want them.

The phone now lists the Mac's folders and sessions. Settings › Mobile on the Mac lists
the phone; **Remove** there signs it out for good.

## 6. Push notifications (needs the developer membership)

1. In the Apple developer portal, Certificates, IDs & Profiles › **Keys**, create a key
   with **Apple Push Notifications service (APNs)** ticked. Download its `.p8` (you can
   only download it once) and note its **Key ID**, and your **Team ID** (top right of
   the portal).
2. On the Mac, Settings › Mobile › Push Notifications: turn it on, fill in the Key ID,
   the Team ID and the app's bundle ID, and **Choose .p8…**.
3. A session that starts waiting for you, or finishes, now buzzes the phone. Tapping the
   notification opens that session.

This is separate from the Mac's own notifications; turning those off doesn't stop these.

## 7. Talking to Maggie from the phone

Maggie's voice (the Mac's Settings › Voice, with an OpenAI API key) can use the phone
as its microphone and speaker. The Mac keeps the conversation, its memory of how you
work and its hold on the sessions; the phone carries the sound.

1. On the phone, tap **Voice** in the sidebar's bottom bar. It is there once the Mac
   runs a Maggie that can talk.
2. Tap **Talk from this iPhone** (or iPad). The first time, allow the microphone. If the
   voice was off on the Mac it starts; if it was paused for quiet it wakes.
3. Talk. What you both say shows as captions. **Mute** keeps the line open but sends
   silence; **Use the Mac** hands the microphone back to the Mac; **Hang Up** ends the
   voice.

Speech plays out loud; held to your ear, the phone switches to its earpiece, as a call
does, and headphones or a headset are used when connected.

The phone keeps listening with the screen locked, as a call would, and keeps its
connection to the Mac while it does. If the connection drops, the Mac's own microphone
takes over until the phone is back, when it takes the microphone again by itself. Audio
goes over the paired connection, so it works anywhere Tailscale reaches.

## Troubleshooting

- **"Mac offline, retrying"** — the phone can't reach the Mac. Check that the Mac is
  awake, Maggie is running with Mobile turned on, and Tailscale is connected on both
  (the Tailscale app shows the Mac as connected). If the QR code had a local network
  address (192.168…) rather than the Tailscale name, it only works at home: pair again,
  or type the Tailscale name in Settings › Mobile › "Address in the QR code" first.
- **"The pairing code expired"** or **"is wrong"** — show a new one with Pair a
  Device…. A code works once, for five minutes, and five wrong tries use it up.
- **"This device isn't paired with the Mac, or was removed"** — it was removed in
  Settings › Mobile, or the Mac's data was reset. Pair again.
- **"Update Maggie on your Mac" / "on this device"** — the two were built from
  different versions. Update the older one.
- **No notifications** — check the Key ID, Team ID and bundle ID in Settings › Mobile;
  its status line shows what Apple last answered. A TestFlight or App Store build uses
  Apple's production service, a build from Xcode the sandbox; the phone tells the Mac
  which.
- **Typing feels slow far from home** — Settings › Predictive Typing shows what you type
  before the Mac echoes it, underlined. Auto turns it on when the connection is slow.
- **No Voice button** — the Mac's Maggie is older than the voice; update it. **"The
  microphone couldn't start"** — another app holds it (a call, say); try again after.
  **The voice fails at once** — the Mac has no OpenAI key: Settings › Voice there.

## Not tested yet

These need the developer account, a real device, or both, so they were not exercised
when the app was built:

- A real push from APNs to a phone (the request is checked against a fake APNs).
- Scanning the QR code with a camera (the Simulator has none; pairing by link is tested).
- Use over 4G/5G through Tailscale (tested on the Mac itself and the local network).
- The voice from a real phone: echo cancellation and Bluetooth headsets (tested in the
  Simulator against the Mac, which shares its microphone and speaker with it).
