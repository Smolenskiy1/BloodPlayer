import asyncio
import hashlib
import json
import mimetypes
import os
import re
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Literal, Optional

from fastapi import Depends, FastAPI, Header, HTTPException, Request, status
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, Field

STREAM_DIR = Path(os.getenv("STREAM_DIR", "/tmp/blood_streams"))
STREAM_TTL_SECONDS = int(os.getenv("STREAM_TTL_SECONDS", "1800"))  # 30 minutes
MAX_DISK_BYTES = int(os.getenv("MAX_DISK_BYTES", str(2 * 1024 * 1024 * 1024)))  # 2 GiB
BLOOD_API_TOKEN = os.getenv("BLOOD_API_TOKEN", "").strip()
YTDLP_COOKIES = os.getenv("YTDLP_COOKIES", "").strip()

SAFE_ID_RE = re.compile(r"^[a-fA-F0-9]{8,64}$")
AUDIO_EXTS = ("m4a", "mp3", "opus", "ogg", "webm", "wav", "flac", "aac")


# MARK: - Cleanup Utilities

def cleanup_streams() -> None:
    STREAM_DIR.mkdir(parents=True, exist_ok=True)
    now = time.time()
    files = []
    for path in STREAM_DIR.iterdir():
        if not path.is_file():
            continue
        try:
            st = path.stat()
            if now - st.st_mtime > STREAM_TTL_SECONDS:
                path.unlink(missing_ok=True)
            else:
                files.append((st.st_mtime, st.st_size, path))
        except OSError:
            continue

    total_bytes = sum(size for _, size, _ in files)
    if total_bytes > MAX_DISK_BYTES:
        # Evict oldest files first until under the disk cap
        files.sort(key=lambda item: item[0])
        for _, size, path in files:
            if total_bytes <= MAX_DISK_BYTES:
                break
            try:
                path.unlink(missing_ok=True)
                total_bytes -= size
            except OSError:
                continue


async def periodic_cleanup() -> None:
    while True:
        cleanup_streams()
        await asyncio.sleep(300)


@asynccontextmanager
async def lifespan(_: FastAPI):
    STREAM_DIR.mkdir(parents=True, exist_ok=True)
    cleanup_streams()
    task = asyncio.create_task(periodic_cleanup())
    try:
        yield
    finally:
        task.cancel()


app = FastAPI(title="bloodPlayer Stream Extractor", version="1.0.0", lifespan=lifespan)


# MARK: - Auth Dependency

def verify_bearer_token(authorization: Optional[str] = Header(default=None)) -> None:
    if not BLOOD_API_TOKEN:
        # If no token configured, deny protected routes to avoid accidental open relay
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="BLOOD_API_TOKEN is not configured on the server.",
        )
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Missing Bearer token.",
        )
    provided = authorization[len("Bearer "):].strip()
    if provided != BLOOD_API_TOKEN:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid API token.",
        )


# MARK: - Request / Response Schemas

class PlaylistRequest(BaseModel):
    url: str = Field(min_length=4, max_length=2048)


class PlaylistItem(BaseModel):
    url: str
    title: str
    artist: Optional[str] = None
    duration_ms: Optional[int] = None
    thumbnail_url: Optional[str] = None


class PlaylistResponse(BaseModel):
    title: str
    items: list[PlaylistItem]


class ResolveRequest(BaseModel):
    url: str = Field(min_length=4, max_length=2048)
    mode: Literal["stream", "download"] = "stream"


class ResolveResponse(BaseModel):
    id: str
    title: str
    artist: Optional[str] = None
    duration_ms: Optional[int] = None
    thumbnail_url: Optional[str] = None
    audio_url: str
    ext: str


# MARK: - Helpers

def base_ytdlp_args() -> list[str]:
    args: list[str] = []
    if YTDLP_COOKIES and Path(YTDLP_COOKIES).is_file():
        args.extend(["--cookies", YTDLP_COOKIES])
    return args


def pick_thumbnail(entry: dict) -> Optional[str]:
    thumb = entry.get("thumbnail")
    if isinstance(thumb, str) and thumb:
        return thumb
    thumbs = entry.get("thumbnails")
    if isinstance(thumbs, list) and thumbs:
        last = thumbs[-1]
        if isinstance(last, dict) and isinstance(last.get("url"), str):
            return last["url"]
    return None


def pick_artist(entry: dict) -> Optional[str]:
    for key in ("artist", "creator", "uploader", "channel"):
        val = entry.get(key)
        if isinstance(val, str) and val.strip():
            return val.strip()
    return None


def pick_duration_ms(entry: dict) -> Optional[int]:
    dur = entry.get("duration")
    if isinstance(dur, (int, float)) and dur > 0:
        return int(dur * 1000)
    return None


async def run_command(cmd: list[str], timeout: float = 90.0) -> tuple[int, str, str]:
    proc = await asyncio.create_subprocess_exec(
        *cmd,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        stdout_b, stderr_b = await asyncio.wait_for(proc.communicate(), timeout=timeout)
    except asyncio.TimeoutError:
        proc.kill()
        await proc.wait()
        raise HTTPException(status_code=504, detail="yt-dlp command timed out.")
    return (
        proc.returncode or 0,
        stdout_b.decode("utf-8", errors="replace"),
        stderr_b.decode("utf-8", errors="replace"),
    )


def find_stream_file(file_id: str) -> Optional[Path]:
    if not SAFE_ID_RE.match(file_id):
        return None
    for ext in AUDIO_EXTS:
        candidate = STREAM_DIR / f"{file_id}.{ext}"
        if candidate.is_file():
            return candidate
    for candidate in STREAM_DIR.glob(f"{file_id}.*"):
        if candidate.is_file():
            return candidate
    return None


def file_range_iterator(path: Path, start: int, end: int, chunk_size: int = 64 * 1024):
    with path.open("rb") as f:
        f.seek(start)
        remaining = end - start + 1
        while remaining > 0:
            data = f.read(min(chunk_size, remaining))
            if not data:
                break
            remaining -= len(data)
            yield data


# MARK: - Endpoints

@app.get("/health")
async def health() -> dict:
    try:
        rc, out, _ = await run_command(["yt-dlp", "--version"], timeout=5.0)
        version = out.strip() if rc == 0 else "unknown"
    except Exception:
        version = "unavailable"
    return {"ok": True, "yt_dlp_version": version}


@app.post("/api/playlist", response_model=PlaylistResponse, dependencies=[Depends(verify_bearer_token)])
async def extract_playlist(req: PlaylistRequest) -> PlaylistResponse:
    url = req.url.strip()
    if not (url.startswith("http://") or url.startswith("https://")):
        raise HTTPException(status_code=400, detail="Only http/https URLs are supported.")

    cmd = [
        "yt-dlp",
        *base_ytdlp_args(),
        "--flat-playlist",
        "--dump-single-json",
        "--no-warnings",
        "--",
        url,
    ]
    rc, out, err = await run_command(cmd, timeout=60.0)
    if rc != 0:
        raise HTTPException(status_code=502, detail=f"yt-dlp failed: {err.strip()[:400]}")

    try:
        data = json.loads(out)
    except json.JSONDecodeError as exc:
        raise HTTPException(status_code=502, detail=f"Invalid yt-dlp JSON: {exc}")

    entries = data.get("entries")
    if isinstance(entries, list):
        title = str(data.get("title") or "Плейлист")
        items: list[PlaylistItem] = []
        for entry in entries:
            if not isinstance(entry, dict):
                continue
            item_url = entry.get("url") or entry.get("webpage_url") or url
            if isinstance(item_url, str) and not item_url.startswith("http"):
                # yt-dlp flat-playlist sometimes returns bare video IDs
                if entry.get("ie_key", "").lower().startswith("youtube"):
                    item_url = f"https://www.youtube.com/watch?v={item_url}"
            items.append(
                PlaylistItem(
                    url=str(item_url),
                    title=str(entry.get("title") or "Без названия"),
                    artist=pick_artist(entry),
                    duration_ms=pick_duration_ms(entry),
                    thumbnail_url=pick_thumbnail(entry),
                )
            )
        return PlaylistResponse(title=title, items=items)

    # Single track response
    return PlaylistResponse(
        title=str(data.get("title") or "Трек"),
        items=[
            PlaylistItem(
                url=str(data.get("webpage_url") or url),
                title=str(data.get("title") or "Без названия"),
                artist=pick_artist(data),
                duration_ms=pick_duration_ms(data),
                thumbnail_url=pick_thumbnail(data),
            )
        ],
    )


@app.post("/api/resolve", response_model=ResolveResponse, dependencies=[Depends(verify_bearer_token)])
async def resolve_track(req: ResolveRequest) -> ResolveResponse:
    url = req.url.strip()
    if not (url.startswith("http://") or url.startswith("https://")):
        raise HTTPException(status_code=400, detail="Only http/https URLs are supported.")

    cleanup_streams()
    file_id = hashlib.sha256(f"{req.mode}:{url}".encode("utf-8")).hexdigest()[:24]

    # Reuse existing fresh file if present
    existing = find_stream_file(file_id)
    meta_cmd = [
        "yt-dlp",
        *base_ytdlp_args(),
        "--no-playlist",
        "--no-warnings",
        "--dump-single-json",
        "--",
        url,
    ]

    if existing is None:
        download_cmd = [
            "yt-dlp",
            *base_ytdlp_args(),
            "--no-playlist",
            "--no-warnings",
            "--no-part",
            "--no-continue",
            "--force-overwrites",
            "--concurrent-fragments", "4",
            "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio",
            "-o", f"{file_id}.%(ext)s",
            "-P", str(STREAM_DIR),
            "--print-json",
            "--",
            url,
        ]
        rc, out, err = await run_command(download_cmd, timeout=180.0)
        if rc != 0:
            raise HTTPException(status_code=502, detail=f"yt-dlp resolve failed: {err.strip()[:400]}")

        existing = find_stream_file(file_id)
        if existing is None:
            raise HTTPException(status_code=500, detail="Audio file was not produced by yt-dlp.")

        try:
            meta = json.loads(out.strip().splitlines()[-1])
        except Exception:
            meta = {}
    else:
        # Refresh mtime for TTL
        os.utime(existing, None)
        rc, out, _ = await run_command(meta_cmd, timeout=30.0)
        try:
            meta = json.loads(out) if rc == 0 else {}
        except Exception:
            meta = {}

    ext = existing.suffix.lstrip(".") or "m4a"
    return ResolveResponse(
        id=file_id,
        title=str(meta.get("title") or "Без названия"),
        artist=pick_artist(meta),
        duration_ms=pick_duration_ms(meta),
        thumbnail_url=pick_thumbnail(meta),
        audio_url=f"/api/audio/{file_id}",
        ext=ext,
    )


@app.get("/api/audio/{file_id}")
async def stream_audio(file_id: str, request: Request, authorization: Optional[str] = Header(default=None)):
    # Allow Range streaming with Bearer token (when configured)
    if BLOOD_API_TOKEN:
        verify_bearer_token(authorization)

    path = find_stream_file(file_id)
    if path is None:
        raise HTTPException(status_code=404, detail="Audio stream not found or expired.")

    file_size = path.stat().st_size
    content_type, _ = mimetypes.guess_type(path.name)
    if not content_type:
        content_type = "audio/mp4" if path.suffix == ".m4a" else "application/octet-stream"

    range_header = request.headers.get("range")
    if range_header:
        match = re.match(r"bytes=(\d+)-(\d*)", range_header)
        if not match:
            raise HTTPException(status_code=416, detail="Invalid Range header.")
        start = int(match.group(1))
        end_str = match.group(2)
        end = int(end_str) if end_str else file_size - 1
        if start >= file_size or end >= file_size or start > end:
            raise HTTPException(status_code=416, detail="Requested range not satisfiable.")

        headers = {
            "Content-Range": f"bytes {start}-{end}/{file_size}",
            "Accept-Ranges": "bytes",
            "Content-Length": str(end - start + 1),
        }
        return StreamingResponse(
            file_range_iterator(path, start, end),
            status_code=status.HTTP_206_PARTIAL_CONTENT,
            media_type=content_type,
            headers=headers,
        )

    headers = {
        "Accept-Ranges": "bytes",
        "Content-Length": str(file_size),
    }
    return StreamingResponse(
        file_range_iterator(path, 0, file_size - 1),
        status_code=status.HTTP_200_OK,
        media_type=content_type,
        headers=headers,
    )
