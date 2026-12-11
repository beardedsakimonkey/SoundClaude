<img width="100" height="100" alt="soundclaude-icon" src="https://github.com/user-attachments/assets/9d006658-a230-45e7-889a-ec46fb5d457a" />

# SoundClaude

SoundClaude is a native macOS SoundCloud client built with SwiftUI and Metal
using SoundCloud's unofficial website API.

> [!NOTE]
> The branch `api-v1` uses SoundCloud's official API, but requires your own API
> key to set up.

This project started out of a desire to have a built-in music visualizer, but
evolved into a pet project for me to explore building a performant, usable,
native macOS app with AI assistance.

The UI aims to be minimal and familiar to SoundCloud users, and favors music
discovery over engagement. As such, discovery features like Related Tracks are
made prominent, while engagement features like Fans are omitted.

## Demo

https://github.com/user-attachments/assets/af0cc49f-d782-40a1-84b5-749c88a87254

## Features

- 📻 Stations that start without interrupting playback, and seamless navigation
  in and out of tracks without the waveform and artwork reloading
- 🫳 Drag and drop any track's artwork into the sidebar to quickly add it to a
  playlist
- 🔀 Full shuffle of your liked tracks, instead of
  [just the loaded tracks](https://github.com/soundcloud/api/issues/476)
- ⚡️ Lightning-fast startup, navigations and interactions via abundant caching
  and prefetching
- 🎨 UI that adapts to the colors of the track artwork, giving each track its
  own theme
- 📺 Two music visualizers, Pistons and Afterglow. Press `V` to open the
  visualizer, then choose a scene in the top right.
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
