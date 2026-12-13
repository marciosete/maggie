# Maggie Mobile

Maggie on an iPhone or iPad: a window onto the Maggie running on your Mac, with its
sidebar, its board and a live terminal. The Mac does the work. Free and MIT licensed,
like the rest of this repository. To set up both halves, see [SETUP.md](SETUP.md).

- `MaggieMobile/`: the app. Its terminal is drawn by libghostty-vt, built from this
  repository. It is also the handset for Maggie's voice (`VoiceHandset.swift`): the
  Mac keeps the conversation, the phone carries the sound.
- `MaggieRemote/`: the protocol package, shared with the Mac app.
- `GhosttyVt/`: the Swift package wrapping libghostty-vt's xcframework.
- `remote-cli/`: a command-line client for checking a Mac end to end.
- `scripts/build.sh [build | test]`: builds the xcframework and the app, and runs its
  tests on an iPad and an iPhone simulator.
- `scripts/archive.sh`: archives the app and, with App Store Connect API credentials,
  uploads it to TestFlight. Each upload needs a higher `CURRENT_PROJECT_VERSION`.

The Mac and the app are released separately, so the protocol stays compatible both
ways: add message kinds and optional fields, and advertise them in `Welcome`
capabilities.
