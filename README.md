<img width="100" height="100" alt="soundclaude-icon" src="https://github.com/user-attachments/assets/9d006658-a230-45e7-889a-ec46fb5d457a" />

# SoundClaude

SoundClaude is a native macOS SoundCloud client built with SwiftUI and Metal
using SoundCloud's unofficial website API.

https://github.com/user-attachments/assets/388c2cad-ca20-458a-adac-376753ccdb5e

## Features

- 📻 Stations that start without interrupting playback
- 🫳 Drag and drop a track's artwork into the sidebar to add it to a
  playlist
- 🔀 Full shuffle of your liked tracks, instead of
  [just the loaded tracks](https://github.com/soundcloud/api/issues/476)
- ⚡️ Lightning-fast startup, navigations and interactions via caching,
  prefetching, and optimistic updates
- 🎨 UI that adapts to the colors of the track artwork or artist banner
- 📺 A 3D physics-based music visualizer
- 🌓 Light and dark mode support

## Requirements

- macOS 14.2 or later

## Install

Download `SoundClaude.dmg` from Releases, open it, and drag `SoundClaude.app` onto
the **Applications** folder. Eject the disk image, then open SoundClaude from
Applications. The app isn't notarized, so macOS blocks the first launch: open it
once, then choose **Open Anyway** in **System Settings → Privacy & Security**. Or
run:

```sh
xattr -dr com.apple.quarantine /Applications/SoundClaude.app
```

## Sign in

Choose **Sign in with SoundCloud** and sign in on the embedded soundcloud.com page.
SoundClaude keeps only the resulting website session token in macOS Keychain.

Alternatively, use **Use an existing browser session** to import a copied
`oauth_token` cookie value from a signed-in soundcloud.com tab. The import
clears the clipboard.

## Building from source

Requires Xcode with the macOS SDK.

```sh
make          # build a Release build and launch it
make debug    # build a Debug build and launch it
make dist     # build a universal, ad-hoc-signed build/SoundClaude.dmg
```

## Disclaimer

SoundClaude is not affiliated with or endorsed by SoundCloud. It relies on
SoundCloud's unofficial website API, which can change or break without notice.

## License

[MIT](LICENSE)
