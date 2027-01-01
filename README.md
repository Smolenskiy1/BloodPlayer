<div align="center">

<img src="docs/assets/logo.png" width="128" height="128" alt="bloodPlayer logo" />

# bloodPlayer

**Лёгкий нативный музыкальный плеер для iOS, macOS, Windows и Android**  
*Blood Obsidian + Native Glass · Metal / Direct3D 11 / GLSL ES визуализатор · Lossless FLAC · Офлайн-режим*

`v1.2.0` · `iOS 17+` · `macOS (Apple Silicon)` · `Windows 11 (x64)` · `Android 8+`

</div>

---

## О приложении

**bloodPlayer** — сверхлёгкий (~3 МБ) кроссплатформенный музыкальный плеер, написанный нативно под каждую операционную систему без Electron и тяжёлых веб-движков:
- **iOS** — SwiftUI + Liquid Glass + AVAudioEngine + Metal-визуализаторы.
- **macOS** — Blood + CoreAudio + Metal GPU-визуализатор + нативный интерфейс.
- **Windows 11** — Blood + WASAPI + Direct3D 11 визуализатор + Fluent-стиль.
- **Android 8+** — Kotlin + Jetpack Compose + Media3 (ExoPlayer) + GLSL ES 3.0 визуализатор + виджет рабочего стола.

---

## Основные возможности

- **Моя волна** — полноэкранная аврора-волна: персональный поток Яндекс Музыки (при подключении и наличии сети) или автоматический переход на локальную/офлайн-волну.
- **Локальная медиатека** — MP3, FLAC, OGG, WAV, M4A, AAC; альбомы, исполнители, плейлисты, поиск, сортировка и бесшовное воспроизведение (Gapless).
- **Яндекс Музыка (опциональный модуль)** — любимые треки, плейлисты, чарт «Новое и популярное», страницы артистов и альбомов, Lossless `FLAC` и метки `E` (Explicit + режим анти-цензуры). При выключении модуля интерфейс полностью скрывается, а токен безопасно сохраняется в системном хранилище.
- **Офлайн-режим** — скачивание отдельных треков и целых плейлистов, кэширование обложек и списков, работа без интернета без зависаний и авто-пропуска.
- **Импорт по ссылке** — YouTube (видео, плейлисты, миксы), SoundCloud и прямые аудиоссылки (поток или сохранение в медиатеку).
- **Звук и визуализаторы** — 10-полосный эквалайзер с 12 пресетами, синхронизированные тексты песен (LRCLIB), GPU-визуализаторы (Metal / D3D11) и поддержка пользовательских `.wgsl`-шейдеров.
- **Темы и оптимизация** — светлая, тёмная и адаптивная (как в системе) темы; режим экономии энергии и режим экономии трафика (MP3 вместо FLAC, компактные обложки).
- **Автообновление** — проверка и установка новых версий из GitHub Releases прямо из Настроек (macOS / Windows).

---

## Быстрая установка

### macOS (Apple Silicon)
Установка одной командой в Терминале:
```bash
curl -fL "https://github.com/Smolenskiy1/BloodPlayer/releases/latest/download/bloodPlayer-1.2.0-arm64.zip" -o /tmp/bloodPlayer.zip && ditto -xk /tmp/bloodPlayer.zip /Applications && xattr -cr /Applications/bloodPlayer.app && rm /tmp/bloodPlayer.zip && open /Applications/bloodPlayer.app
```

### Windows 11 (x64)
Установка одной командой в PowerShell:
```powershell
$d="$env:LOCALAPPDATA\bloodPlayer"; Stop-Process -Name bloodPlayer -ErrorAction SilentlyContinue; mkdir $d -Force | Out-Null; curl.exe -fL "https://github.com/Smolenskiy1/BloodPlayer/releases/latest/download/bloodPlayer-1.2.0-win-x64.zip" -o "$d\bp.zip"; Expand-Archive "$d\bp.zip" $d -Force; rm "$d\bp.zip"; Start-Process "$d\bloodPlayer.exe" -WorkingDirectory $d
```
