# bloodPlayer (macOS)

Нативный локальный аудиоплеер для macOS на языке Blood.

    ./app/bloodplayer/build.sh        собирает out/bloodPlayer.app

## Архитектура

- `state.blood`, `on.blood`, `hear.blood`, `draw/` — интерфейс на `pkg/ui`, системный шрифт SF Pro, SF Symbols, CoreAnimation-оверлей прогресс-бара (`Look.apart`).
- `player.blood` — поток воспроизведения: `sound.File` (ExtAudioFile) + `vorbis.Decoder` (чистый Blood) + `sound.Eq` + `sound.Speaker` (CoreAudio).
- `index.blood`, `local_lib.blood` — локальная индексация альбомов, авторов, плейлистов, главной страницы и поиска.
- `screen.blood` — визуализаторы на Metal (`visuals.metal`).
- `workers.blood` — обложки (встроенные и из папки), тексты песен (встроенные и `.lrc`), сохранение состояния.
- `mac/bloodplayer.m` — нативная оболочка macOS: меню, медиаклавиши, Now Playing, `NSOpenPanel`, Finder, fullscreen, IOSurface/Metal текстуры.

## Хранилище данных

- `~/Library/Application Support/bloodPlayer`: `state.json`, `library.json`, `Visuals/`
- `~/Library/Caches/bloodPlayer`: кэш обложек
