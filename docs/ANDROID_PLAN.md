# bloodPlayer — план переноса на Android

> Статус: **утверждён · Этап 7 следующий (QA и релиз)** · Целевая платформа: Android (`android/` в монорепозитории)
> Источники требований: `docs/SPEC.md`, `docs/DESIGN_SYSTEM.md`, `docs/FEATURE_MATRIX.md`, `docs/QA_CHECKLIST.md`, `AGENTS.md`
> Этап 0 (каркас + CI + токены): выполнено 2027-01-01 — модуль `android/`, `release-android.yml`, столбец Android в `FEATURE_MATRIX.md`, release-keystore (base64 в GitHub Secrets).
> Этап 1 (аудиодвижок): выполнено 2027-01-02 — Media3 + MediaSessionService (фон, экран блокировки, гарнитура, аудиофокус, `ACTION_AUDIO_BECOMING_NOISY`), `PlaybackHistory`, демо-очередь из WAV-тонов.
> Этап 2 (локальная медиатека и навигация): выполнено 2027-01-02 — Room + DataStore, MediaStore-сканер, «Недавнее»/«Альбомы», Медиатека (фильтры/поиск/CRUD плейлистов), полноэкранный плеер + мини-плеер, тема в Настройках.
> Этап 3 (Яндекс Музыка и «Моя волна»): выполнено 2027-01-02 — `YandexMusicApi` (порт Swift-клиента: OkHttp + Kotlinx Serialization), токен в Keystore/EncryptedSharedPreferences, вход/синхронизация (лайки чанками, плейлисты), стриминг Lossless FLAC + fallback MP3 320, анти-цензура, глобальный поиск, волна (Я.Музыка ↔ локальная).
> Этап 4 (офлайн-режим, обложки и скрытые плейлисты): выполнено 2027-01-02 — Coil 3 (`CoverImage`), `OfflineManager` (`offline/` + `offline_covers/`), скачивание/удаление треков и плейлистов, раздел «Скачанные треки» (`bloodplayer:offline`), сохранение `isHidden` при синке, офлайн-режим и Snackbar-ошибки, размер кэша и офлайн-файлов в Настройках.
> Этап 5 (тексты, эквалайзер и визуализатор): выполнено 2027-01-02 — `LyricsClient` (LRCLIB + `lyrics_cache`, ленивая загрузка в `LyricsSheet` с перемоткой по строкам), 10-полосный EQ (`DynamicsProcessing` API 28+ / `Equalizer` fallback, 12 пресетов, кривая АЧХ), 5 GLSL ES 3.0 визуализаторов (`GLSurfaceView`, отключение при экономии энергии).
> Этап 6 (ссылки, виджет и автообновление): выполнено 2027-01-02 — `StreamExtractorClient` (прямое аудио / YouTube InnerTube / `og:audio`), диалог импорта по ссылке в Медиатеке, виджет рабочего стола (`BloodWidgetProvider` ↔ `BloodPlayerService`), `UpdateChecker` + `FileProvider` для установки `.apk` из GitHub Releases.

Android — **4-я платформа** в монорепозитории, рядом с `bloodPlayer/` (iOS), `macos/` и `windows/`.
Перенос **ручной** (переписывание логики с Swift на Kotlin) — декларативный подход SwiftUI и Jetpack Compose
совпадает по концепциям, что сильно ускоряет перенос UI.

---

## 0. Стек и архитектура

### Стек (решение от 2027-01-01)
| Слой | Технология |
|---|---|
| UI | **Kotlin + Jetpack Compose + Material 3**, полностью нативно, по токенам `DESIGN_SYSTEM.md` |
| Аудио | **Media3 / ExoPlayer + MediaSessionService** (фоновое воспроизведение, экран блокировки, гарнитура, `ACTION_AUDIO_BECOMING_NOISY`, FLAC/Hi-Res, эквалайзер через `AudioEffect`) |
| Сеть | **OkHttp + Kotlinx Serialization** (Яндекс Музыка API, «Моя волна», `substituted`/`realId`, анти-цензура, тексты LRCLIB) |
| Данные | **Room + DataStore** (библиотека, скрытые плейлисты, кэш плейлистов и офлайн-треков) |
| Обложки | **Coil 3** (дисковый + memory кэш) + отдельное хранилище обложек офлайн-треков |
| Визуализатор | **GLSL ES (OpenGL ES 3.0 / `GLSurfaceView`)** — перенос из `bloodPlayer/Visualizers/Shaders.metal` |
| Сборка | **Gradle (Kotlin DSL)** + `.apk` через GitHub Actions (`release-android.yml`) |

### Модули Gradle (Kotlin Multiplatform не нужен — Android-only)
| Модуль | Назначение | Маппинг с iOS |
|---|---|---|
| `:app` | Compose UI, навигация, диаграмма экранов | `bloodPlayer/Views/*.swift` |
| `:core:model` | `Song`, `Playlist`, DTO ЯМ, URI-схемы | `bloodPlayer/Models/` |
| `:core:data` | Room/DataStore, `SongStore`, `state.json`-эквивалент, офлайн-кэш | `StatePersistence.swift`, `LocalLibraryScanner.swift` |
| `:core:network` | YM API, LRCLIB, стрим-экстрактор, анти-цензура | `YandexMusicClient.swift`, `LyricsClient.swift`, `StreamExtractorClient.swift` |
| `:core:audio` | Media3, MediaSessionService, EQ, FFT | `AudioEngine.swift`, `SpectrumAnalyzer.swift`, `EqualizerView.swift` |
| `:core:visualizers` | GLSL ES рендереры | `Visualizers/Shaders.metal`, `VisualizerView.swift` |
| `:core:designsystem` | Токены Blood Obsidian / Warm Porcelain | `Theme/`, `docs/DESIGN_SYSTEM.md` |

### Ключевые параметры
- `minSdk 26` (Android 8.0), `targetSdk 35`, Kotlin DSL, `versionCode` = версия релиза.
- Пакет: `app.bloodplayer` (уточнить перед Этапом 0).
- Секреты: токен ЯМ — **только** Android Keystore / EncryptedSharedPreferences (по инварианту AGENTS.md: «не логировать, не писать в state»).
- Персистенция: эквивалент `state.json` → Room + атомарная запись; токены отдельно.

---

## 1. Маппинг экранов и сервисов (iOS → Android)

| iOS (`bloodPlayer/`) | Android (`:app`) | Этап |
|---|---|---|
| `HomeView.swift` | `HomeScreen` (aurora-волна, «Недавнее», альбомы) | 2 |
| `LibraryView.swift` | `LibraryScreen` (фильтры, плейлисты, скрытые) | 2, 4 |
| `SearchView.swift` | `SearchScreen` (локальная + ЯМ, без подсказки «вставьте ссылку») | 3 |
| `FullscreenPlayerView.swift` | `PlayerScreen` (обложка, прогресс, текст, очередь) | 2, 5 |
| `MiniPlayerBar.swift` | `MiniPlayer` (плавающий, скруглённый, `R_XL`) | 2 |
| `PlaylistDetailView.swift` | `PlaylistScreen` | 2, 4 |
| `SettingsView.swift` | `SettingsScreen` (тема, кэш, экономия, офлайн, обновления) | 2, 6 |
| `LinkImportSheet.swift` | `LinkImportSheet` (кнопка `+`, строка со значком ссылки) | 6 |
| `EqualizerView.swift` | `EqualizerScreen` (10 полос + пресеты + кривая АЧХ) | 5 |
| `VisualizerView.swift` | `VisualizerView` (`GLSurfaceView` + GLSL ES) | 5 |
| `PlayerStore.swift` | `PlayerController` (ViewModel + Media3) | 1 |
| `Services/YandexMusicClient.swift` | `:core:network` → `YandexMusicApi` | 3 |
| `Services/LyricsClient.swift` | `:core:network` → `LyricsClient` (LRCLIB-каскад) | 5 |
| `Services/StreamExtractorClient.swift` | `:core:network` → `StreamExtractor` (`yt:`/URL) | 3, 6 |
| `Services/LocalLibraryScanner.swift` | `:core:data` → `MediaStoreScanner` / SAF | 2 |
| `Services/CoverCache.swift` | Coil 3 + `offline_covers/` | 4 |
| `Services/StatePersistence.swift` | Room + DataStore | 2 |
| `Services/KeychainStore.swift` | EncryptedSharedPreferences / Keystore | 3 |
| `Audio/AudioEngine.swift` | `:core:audio` → `AudioEngine` (Media3) | 1 |
| `Audio/SpectrumAnalyzer.swift` | `:core:audio` → `SpectrumAnalyzer` (FFT) | 5 |
| `Visualizers/Shaders.metal` | `:core:visualizers` → GLSL ES шейдеры | 5 |

---

## 2. Этапы

> **Результат каждого этапа — собираемый `.apk` из GitHub Actions** (`release-android.yml`),
> чтобы прогресс можно было тестировать на телефоне после каждого шага.

### Этап 0. Каркас проекта и CI
- [ ] Создать модуль `android/`: Gradle Kotlin DSL, `minSdk 26`, `targetSdk 35`, модули по §0.
- [ ] Иконка приложения, токены **Blood Obsidian** / **Warm Porcelain** (`docs/DESIGN_SYSTEM.md` §2), шрифты, темы Адаптивная / Тёмная / Светлая.
- [ ] CI: `.github/workflows/release-android.yml` по аналогии с `release-windows.yml` (workflow_dispatch + тег, `gradle assembleRelease`, `upload-artifact`, публикация `.apk` в GitHub Release; подпись — отладочная на старте, затем keystore-секреты).
- [ ] Расширить `docs/FEATURE_MATRIX.md` столбцом **Android** (колонка `✅`/`⏳`), обновить `AGENTS.md` (заголовок и порядок работы → 4 платформы).
- [ ] Каркас навигации: нижний таб-бар (Главная / Медиатека / Поиск / Настройки) + маршруты плеера, плейлиста, автора, ссылки.

### Этап 1. Аудиодвижок и системная интеграция
- [ ] Media3 (ExoPlayer) + `MediaSessionService`: фоновое воспроизведение, уведомление, экран блокировки, управление с гарнитуры.
- [ ] Локальные форматы: MP3, FLAC, M4A, AAC, OGG, WAV; метки `FLAC`/`E` (SPEC §2 — once `true`, не сбрасывать).
- [ ] Очередь: следующий/предыдущий, shuffle, repeat, перетаскивание порядка, история.
- [ ] Системные события: `ACTION_AUDIO_BECOMING_NOISY` (пауза при отключении наушников), аудиофокус, синхронизация паузы с уведомлением.
- [ ] Реализация «Волна»-инварианта: **не** авто-переключать на нескачанный трек без сети (пауза + уведомление).

### Этап 2. Локальная медиатека и навигация
- [ ] Сканирование через MediaStore + SAF: папки, метаданные, встроенные обложки; ID3/Ogg-метаданные.
- [ ] Экраны: **Главная** (волна без рамок, «Недавнее», альбомы), **Медиатека** (Все / Плейлисты / Альбомы / Авторы / Скрытые; поиск; CRUD плейлистов, защита от дубликатов), **мини-плеер + полноэкранный плеер** (обложка, прогресс, текст, очередь, переход на автора), **Настройки** (тема, кэш, экономия энергии/трафика, офлайн, обновления).
- [ ] Персистенция: Room (библиотека, состояние, плейлисты), атомарная запись, обратная совместимость (все новые поля — nullable/дефолт).
- [ ] Спец-плейлисты по URI-схемам SPEC §1: `bloodplayer:local`, `bloodplayer:liked`, `bloodplayer:offline`.

### Этап 3. Интеграция с Яндекс Музыкой и «Моя волна»
- [ ] Вход: встроенный WebView OAuth **или** вставка токена/ссылки (кнопка-значок буфера, инвариант AGENTS.md). Токен — в EncryptedSharedPreferences, не в Room.
- [ ] API (SPEC §4): плейлисты, «Мне нравится» (чанки 50+100), альбомы, страница автора (`/artists/<id>/brief-info`), чарт.
- [ ] Глобальный поиск: локальная библиотека + живой `/search` (треки/альбомы/плейлисты, **без** подсказки «вставьте ссылку»).
- [ ] Стриминг: приоритет Lossless (`/get-file-info` + HMAC-SHA256, fallback CDN, кэш 10 мин) → fallback MP3 320 (`/tracks/<id>/download-info` + MD5). Ориентир на `realId` (не `id` из альбома) во избежание дубликатов.
- [ ] Анти-цензура (уровень 1): поиск Explicit-альтернативы перед воспроизведением, `markExplicit`, переключатель в Настройках.
- [ ] «Моя волна» (`/rotor/station/user:onyourwave/tracks`): жёлто-оранжевый градиент (`#FF3B1F → #FFB800`) при модуле+интернете; локальная волна (синий `#2A6BFF → #16123A`) по скачанным/локальным трекам. `waveGeneration`, `ymWaveSeen`, сброс при старте без автозапуска, **без скачивания** в волне.

### Этап 4. Офлайн-режим, обложки и скрытые плейлисты
- [ ] Кэш обложек: Coil 3 (memory+disk) + отдельное хранилище обложек скачанных треков (`offline_covers/` — не чистится кнопкой «Очистить кэш»).
- [ ] Скачивание: отдельные треки, плейлисты, альбомы; кнопки «Скачать» / «Скачать (N/M)» / «Скачано»; прогресс.
- [ ] Удаление: кнопка в строке, «Удалить все» в «Скачанных», «Удалить скачанные» в Настройках; размер кэша и офлайн-треков в Настройках.
- [ ] Кэш структуры плейлистов со скачанными треками (`cachedYMPlaylists`, `cachedYMLikedIDs` и т.д. — SPEC §2); запрет авто-переключения на недоступный онлайн-трек в офлайне.
- [ ] Скрытые плейлисты: `ymHidden`/`ymUnpinned` не возвращаются после sync; фильтр «Скрытые», «Добавить в скрытые» / «Убрать из скрытых».

### Этап 5. Тексты, эквалайзер и визуализатор
- [ ] Тексты LRCLIB (SPEC §5): локальный `lyrics_cache` → каскад `/api/get` → `/api/search` → primary-artist; ранний обрыв потока; сохранение в кэш. Загрузка **только** при открытии панели/экрана текста.
- [ ] Эквалайзер: 10 полос + пресеты + кривая АЧХ (`AudioEffect` / `DynamicsProcessing` или собственный DSP).
- [ ] Визуализатор: перенос `bloodPlayer/Visualizers/Shaders.metal` → **GLSL ES (OpenGL ES 3.0)**, `GLSurfaceView`; режим экономии энергии (отключение шейдеров в Настройках, как на iOS).

### Этап 6. Парсинг по ссылке, виджет и автообновление
- [ ] Импорт по ссылке (`+` → строка со значком ссылки): треки и плейлисты, воспроизведение и сохранение; `yt:`/прямые URL через стрим-экстрактор.
- [ ] Виджет рабочего стола: Glance / AppWidgetProvider, синхронизирован с MediaSession (пауза ↔ состояние виджета).
- [ ] Автообновление (SPEC §7): GitHub Releases API, semver-сравнение, скачивание и установка `.apk` (интент установки / session-based).

### Этап 7. QA и первый релиз
- [ ] Прогон по `docs/QA_CHECKLIST.md` + Android-специфика: тёмная/светлая/адаптивная темы, авиарежим (офлайн), Bluetooth-наушники (noisy), обложки, скрытые плейлисты, фоновое воспроизведение, экран блокировки.
- [ ] Доп. Android-проверки: автопауза при снятии наушников, виджет, разрешения (READ_MEDIA_AUDIO, POST_NOTIFICATIONS), аккумулятор в фоне, ротация/сворачивание.
- [ ] Android `.apk` в общий процесс релизов (`release.yml` / отдельный job) + ссылка в `README.md`.

---

## 3. Порядок работ и риски

### Зависимости этапов
```
Этап 0 ──► Этап 1 ──► Этап 2 ──► Этап 3 ──► Этап 4 ──► Этап 5 ──► Этап 6 ──► Этап 7
(каркас)   (аудио)    (медиатека) (ЯМ+волна) (офлайн)  (тексты/EQ/виз.) (ссылка/виджет) (QA/релиз)
```
- Этапы 2–5 можно вести **параллельно** после 0–1 (разные модули), но релиз — только после 7.
- Первый «пользовательский» результат — конец Этапа 2 (локальный плеер без ЯМ).

### Риски
| Риск | Митигация |
|---|---|
| Секреты ЯМ на Android | Keystore/EncryptedSharedPreferences; не логировать; удаление только кнопкой «Выйти» |
| FLAC/Hi-Res + фоновый стриминг на слабых устройствах | Media3 adaptive, экономия трафика (MP3), проверка на реальном устройстве |
| Перенос 12 шейдеров Metal → GLSL ES | Крупнейший ручной блок; выносится в отдельный модуль; режим экономии энергии |
| Автоустановка `.apk` из приложения | `PackageInstaller`/интент установки; fallback — скачивание файла |
| Паритет функций (FEATURE_MATRIX) | Обновлять матрицу на каждом этапе (правило AGENTS.md) |

---

## 4. Что нужно от тебя перед стартом

1. **Android-устройство для теста?** (или сначала только APK через GitHub Actions)
2. **Пакет/namespace**: `app.bloodplayer` — ок? (меняется до Этапа 0 дёшево)
3. **Подпись APK**: отладочная на старте / свой keystore в секретах GitHub?
4. Подтверждение порядка: начинаем с **Этапа 0** (каркас + CI + FEATURE_MATRIX)?
