# Единая спецификация bloodPlayer

Документ описывает общее поведение, контракты данных и сетевые протоколы для **iOS**, **macOS** и **Windows**.

---

## 1. Схемы URI (единые для всех ОС)

### Треки (`Song.uri` / `Song.id`)
- `file:///...` — локальный аудиофайл (из папок пользователя или импорта).
- `yt:<url>` — потоковый трек по ссылке (YouTube, SoundCloud, прямой аудио-URL).
- `ym:<trackId>` — трек Яндекс Музыки. При загрузке/кэшировании **не терять** исходный `ymId`.

### Специальные плейлисты
- `bloodplayer:wave` — временный плейлист «Волна» (переключается между Локальной волной / По ссылке и Я.Музыка).
- `bloodplayer:liked` — локальные любимые треки.
- `bloodplayer:local` — все локальные файлы на устройстве.
- `bloodplayer:offline` — скачанные удалённые треки (офлайн-кэш).
- `offline_album:<title>` — альбом, собранный из скачанных треков (для доступа без интернета).
- `ym:liked` — «Мне нравится» Яндекс Музыки.
- `ym:pl:<kind>` (или `ym:pl:<ownerUid>:<kind>`) — плейлист Яндекс Музыки.
- `ym:album:<albumId>` — альбом Яндекс Музыки.
- `ym:chart` — чарт / новинки Яндекс Музыки.
- `ym_artist:<artistId>:<name>` / `artist:<name>` — страница автора.

---

## 2. Модель `Song` и сохранение состояния (`state.json`)

Минимальные обязательные поля `Song`:
- `id`, `uri`, `title`, `artist`, `album`, `durationMs`, `coverRef`, `addedAt`

Опциональные поля (всегда backward-compatible):
- `ymId?: String` — исходный ID трека ЯМ.
- `isExplicit?: Bool` — метка `E` (без цензуры). Once `true`, не сбрасывать на `false`/`nil` при merge.
- `isLossless?: Bool` — метка `FLAC` (lossless). Once `true`, не сбрасывать при merge.
- `version?: String` — версия трека (например, `Clean`, `Radio Edit`, `Remix`).
- `ymArtistId?: String` — ID основного исполнителя в ЯМ.
- `ymArtistCoverRef?: String` — обложка исполнителя из ЯМ.

Правила персистенции:
- **Атомарная запись** через временный файл (`state.json.tmp.*` → replace).
- **Токены** не сохраняются в `state.json` (только Keychain / Credential Manager).
- **Кэшированные данные для офлайна** (опциональные поля в `state.json`):
  - `offlineFiles` (`song.id → filename`)
  - `cachedYMPlaylists`, `cachedYMLikedIDs`, `cachedYMChartIDs`, `cachedYMAlbumPages`, `cachedYMArtistPages`, `cachedYMLikedPlaylistURIs`, `ymArtistCoverCache`
  - `ymHidden`, `ymUnpinned`, `likedPlaylistURIs`, `pinnedPlaylistURIs`, `customPlaylistOrder`

---

## 3. Хранилища (разделение кэша и офлайна)

| Тип данных | Путь (iOS) | Назначение | Очистка кнопкой «Очистить кэш» |
| --- | --- | --- | :---: |
| Офлайн-треки | `Application Support/bloodPlayer/offline/` | Скачанные треки | Нет (отдельная кнопка) |
| Защищённые обложки | `Application Support/bloodPlayer/offline_covers/` | Обложки скачанных треков и плейлистов | Нет |
| Кэш текстов LRC | `Application Support/bloodPlayer/lyrics_cache/` | Синхронизированные и обычные тексты | Нет |
| Временные потоки | `Caches/bloodPlayer/streams/` | Буфер текущего стрима | Да |
| Временные обложки | `Caches/bloodPlayer/covers/` | Прочие обложки | Да |

Обе директории `offline*` и `lyrics_cache` помечаются `isExcludedFromBackup = true`.

---

## 4. Яндекс Музыка API (`https://api.music.yandex.net`)

Заголовок: `Authorization: OAuth <token>`, `Accept-Language: ru`.

- **Аккаунт:** `GET /account/status`
- **Лайки треков:** `GET /users/<uid>/likes/tracks` → батч `POST /tracks` (чанки: первый 50 для быстрого старта UI, далее по 100, без жёсткого лимита).
- **Лайк/дизлайк трека:** `POST /users/<uid>/likes/tracks/add-multiple` / `remove` (`track-ids`).
- **Плейлисты:** `GET /users/<uid>/playlists/list`, содержимое `GET /users/<uid>/playlists/<kind>`.
- **Лайки плейлистов:** `GET /users/<uid>/likes/playlists`, `add-multiple` / `remove` (`playlist-ids=<ownerUid>:<kind>`).
- **Чарт:** `GET /landing3/chart`.
- **Поиск:** `GET /search?type=track&text=<query>&page=0` (и `type=artist` для обложек/ID авторов).
- **Страница автора:** `GET /artists/<id>/brief-info` (био, жанры, слушатели, популярные треки, альбомы, похожие).
- **Альбом:** `GET /albums/<id>/with-tracks`.
- **Парсинг треков:** ориентироваться на поле `realId` (не `id` вложенного альбома) во избежание дубликатов.
- **Стриминг (приоритет Lossless):**
  1. `GET /get-file-info` с HMAC-SHA256 (`codecs=flac,aac,he-aac,mp3`, `quality=lossless`, `transports=raw`, клиент `YandexMusicDesktopAppWindows/5.13.2`), поддержка списка запасных CDN URL и кэш 10 мин.
  2. Fallback: `GET /tracks/<id>/download-info` → XML → MD5-подпись `md5("XGRlBW9FXlekgbPrRHuSiA" + pathWithoutLeadingSlash + s)` → 320 kbps MP3.
- **Моя волна:** `GET /rotor/station/user:onyourwave/tracks` (`?queue=<lastTrackId>` при `rest.count <= 2`).
  - Счётчик поколений (`waveGeneration`) отбрасывает устаревшие ответы при переключении режима.
  - `ymWaveSeen: Set<String>` исключает повторы внутри сессии.
  - При старте приложения старая Я.Волна сбрасывается и загружается свежей пачкой **без автозапуска**.
- **Анти-цензура (уровень 1):** перед загрузкой/воспроизведением не-explicit трека искать explicit-альтернативу через `/search?type=track` (совпадение названия без clean-маркеров, артиста, отсутствие remix/slowed/live расхождений, `|Δduration| <= 15s`). При успехе — `markExplicit(song.id)`.

---

## 5. Тексты песен (LRCLIB: `https://lrclib.net`)

Заголовок: `User-Agent: bloodPlayer/1.0 (<OS>)`.
1. Проверка локального `lyrics_cache` (мгновенный офлайн-хит).
2. Очистка названия: отрезать после `" | "`, убрать `(...)` и `[...]`, разбить по `" — " / " – " / " - "`, выделить основного артиста (до `,`, `;`, `feat.`, `ft.`, `x`).
3. Каскад запросов: `/api/get` → `/api/search` → `/api/get` (primary artist) → `/api/search?q=<primary> <title>` → `/api/search?q=<title>`.
4. Потоковый ранний обрыв (`URLSession.bytes` / аналог): прерывать запрос сразу после получения закрытого `"syncedLyrics"` (или `"plainLyrics"` спустя ~1.2 с), чтобы не ждать огромный хвост `hasWordSync`.
5. Успешный результат сохраняется в `lyrics_cache`.

---

## 6. Ключевые UX-правила

- **«Волна»:**
  - Синяя круглая кнопка `waveform` — Локальная волна (если ничего не добавлено по ссылке, играет локальные треки) / режим «По ссылке».
  - Красно-оранжевая градиентная капсула **`Я.Музыка`** — только если модуль включён и пользователь авторизован.
  - В режиме `Я.Музыка` скрыты shuffle, фильтр, сортировка.
  - Скачивание в «Волне» на iOS отключено.
- **Поиск (внутри Медиатеки):** только треки, альбомы и плейлисты (без подсказки «вставьте ссылку»); ссылки добавляются отдельной синей кнопкой `link.circle.fill` в тулбаре.
- **Полноэкранный плеер:** при выключенных шейдерах — квадратная обложка по центру + сильно размытый фон из этой же обложки.
- **Офлайн:** не авто-переключать на следующий нескачанный трек при отсутствии сети; ставить на паузу и уведомлять пользователя.

---

## 7. Автообновление (macOS и Windows)

- **Источник:** GitHub Releases API `https://api.github.com/repos/Smolenskiy1/BloodPlayer/releases/latest`.
- **Версия клиента:** `BLOOD_APP_VERSION` (`"1.0.0"`), сравнивается с `tag_name` (без префикса `v`) по semver (`major.minor.patch`).
- **Ожидаемые ассеты релиза:**
  - **macOS:** `.dmg` (или `*mac*.zip`) — скачивается во временную папку, отвязанный shell-скрипт дожидается выхода PID, монтирует/распаковывает `bloodPlayer.app`, заменяет текущий бандл, снимает карантин (`xattr -cr`) и перезапускает приложение.
  - **Windows:** `.exe` (или `*win*.zip`) — скачивается в `%TEMP%`, отвязанный `.bat`-скрипт дожидается выхода процесса, заменяет текущий `.exe` (через `move /y`) и перезапускает приложение.
- **Важно:** для работы проверки и скачивания без авторизации репозиторий с релизами должен быть **публичным** (либо необходимо использовать отдельный публичный репозиторий для релизов).
