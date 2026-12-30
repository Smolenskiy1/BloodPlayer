# bloodPlayer

A local music player for Windows 11, written in Blood.

    .\build.ps1        builds out\bloodPlayer.exe

Then run `out\bloodPlayer.exe`. **V** turns the window into the visualizer and back, **Ctrl+K** finds and does everything; the other keys are under Settings.

## How it is put together

Five kinds of threads, which talk through channels only:

- the window: `state.blood` is everything it shows, `on.blood` is what happens, `draw/` draws it. It waits for nobody.
- the player (`player.blood`): a song's bytes through the decoder and the equalizer to the speaker, the next song right behind the last frame.
- the library (`index.blood`): indexes local folders into albums, artists, playlists, Home shelves, and instant search.
- the visuals (`screen.blood`): draws via Direct3D 11 HLSL (`visuals/win`) and hands RGBA8 frames to the window; it rests when nobody sees them.
- two workers for covers, lyrics, and files (`workers.blood`).

`win/blood_win.c` is the native Windows 11 glue: folder picker (`IFileOpenDialog`), global media keys, clipboard, Explorer reveal, dark titlebar (DWM), fullscreen, window drag, memory/CPU metrics, and wake.

## Where it keeps things

- `%APPDATA%\bloodPlayer`: `state.json` (where it was), `library.json` (what it showed), `Visuals` (your own `.wgsl` files)
- `%LOCALAPPDATA%\bloodPlayer\cache`: decoded cover art

## Tests

    blood check app/bloodplayer
    blood test app/bloodplayer
    blood test vorbis
    blood test visuals
