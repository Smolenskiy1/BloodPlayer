# bloodPlayer

A local music player for Windows 11, based on [bloodPlayer](https://github.com/awesamarth/bloodify). It plays music folders on your PC and turns into a full-window D3D11 visualizer.

It is written in [Blood](https://blood-lang.org), including the Ogg Vorbis decoder, with thin C layers for Windows 11 APIs (WASAPI, Media Foundation, Direct3D 11 HLSL shaders, DWM, global media keys, and folder picker).

## What you need

- Windows 11
- Blood 0.0.23 and LLVM/Clang 21 (`build.ps1`) to build from source

## What it does

- Indexes local music folders by albums, artists, playlists, Home shelves, and instant search
- Supports MP3, AAC, M4A, ALAC, FLAC, WAV, AIFF (via Windows Media Foundation) and Ogg Vorbis (pure Blood)
- Likes, custom playlists, drag and drop, undo/redo, queue, shuffle, repeat
- Embedded and sibling `.lrc` synced lyrics
- Ten-band equalizer with presets
- Five built-in audio-reactive Direct3D 11 visuals (`melt`, `light-show`, `blocks`, `tunnel`, `minimal`) plus custom `.wgsl` files
- Global media keys, layout-independent hotkeys (English + Russian ЙЦУКЕН), fully localized Russian UI

## Keys

| | |
| --- | --- |
| Space | play and pause |
| Ctrl+← / Ctrl+→ | previous, next track |
| ← / → | 5 seconds back / forward |
| Ctrl+↑ / Ctrl+↓ | volume up / down |
| Ctrl+K | command palette |
| Ctrl+L or / | search |
| Ctrl+F | find in this list |
| V | visualizer |
| L Q E P | lyrics, queue, equalizer, now playing |
| S R M | shuffle, repeat, mute |
| A | add to playlist |
| Ctrl+N | new playlist |
| Alt+← / Alt+→ | back, forward |
| Ctrl+Z / Ctrl+Shift+Z | undo, redo |
| Ctrl+1 / Ctrl+3 / Ctrl+4 | Home, Liked Songs, On This PC |
| F11 | full screen |
| Del | delete selected item |
| Ctrl+, | settings |
| ? | all keys |

## Build it

```powershell
.\build.ps1
```

Outputs `out\bloodPlayer.exe` and copies fonts into `out\fonts\`.

[app/bloodplayer](app/bloodplayer/README.md) describes how the app is put together. Packages: [vorbis](vorbis/README.md) (decoder), [sound](sound/README.md) (WASAPI speaker, equalizer, Media Foundation files), and [visuals](visuals/README.md) (audio analysis & shaders).

## Licence

MIT, see [LICENSE](LICENSE). [NOTICE](NOTICE) names upstream dependencies.
