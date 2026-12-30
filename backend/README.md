# bloodPlayer Stream Extractor Backend

Лёгкий self-hosted сервис на Python 3.12 + FastAPI + `yt-dlp` + `ffmpeg` для iOS-приложения **bloodPlayer**.

## Запуск через Docker Compose

```bash
cp .env.example .env
# Задайте надёжный BLOOD_API_TOKEN в .env
docker compose up -d --build
```

## Проверка работы

```bash
curl http://localhost:8080/health
```

## Эндпоинты
- `GET /health` → `{ "ok": true, "yt_dlp_version": "..." }`
- `POST /api/playlist` (Bearer) → `{ "url": "https://..." }`
- `POST /api/resolve` (Bearer) → `{ "url": "https://...", "mode": "stream" | "download" }`
- `GET /api/audio/{id}` (Bearer, поддержка HTTP `Range` / `206 Partial Content`)
