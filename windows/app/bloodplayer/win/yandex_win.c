// Optional Yandex Music API client, LRCLIB fast lyrics fetcher, offline cache manager,
// and GitHub Releases auto-updater for Windows 11.
// Uses built-in curl.exe (--ssl-no-revoke), Win32 CryptoAPI (MD5), and embedded pure-C SHA-256/HMAC/Base64
// — zero external dependencies or extra linker flags.
// OAuth token is stored only in %APPDATA%\bloodPlayer\ym_token.dat (never in state.json or logs).
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <wincrypt.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

extern void bl_push_event_ext(int32_t what, double value);
extern void bl_push_thumb_ext(const char *msg, size_t len);

#define BLOOD_APP_VERSION "1.2.0"
#define BLOOD_UPDATE_REPO "Smolenskiy1/BloodPlayer"

// Event codes (Windows):
//   51 = YM sync done
//   52 = YM playlist loaded
//   53 = YM track audio ready (id\nfile:path\nlossless\nexplicit; 0.0 play/cache, 2.0 offline dl)
//   54 = YM My Wave loaded (0.0 fresh, 2.0 append, 1.0 error)
//   55 = LRCLIB lyrics loaded
//   56 = YM catalog search loaded (query\ntsv_path)
//   57 = Auto-update check (1.0 update available, 0.0 up-to-date, -1.0 error)

static SRWLOCK g_ym_lock = SRWLOCK_INIT;
static char g_ym_sync_res[2048];
static size_t g_ym_sync_len = 0;
static char g_ym_pl_res[2048];
static size_t g_ym_pl_len = 0;
static char g_ym_wave_res[2048];
static size_t g_ym_wave_len = 0;
static char g_ym_lrc_res[2048];
static size_t g_ym_lrc_len = 0;
static char g_ym_search_res[2048];
static size_t g_ym_search_len = 0;
static char g_ym_upd_res[4096];
static size_t g_ym_upd_len = 0;
static char g_ym_artist_res[4096];
static size_t g_ym_artist_len = 0;

#define YM_ALBUM_Q_CAP 16
static char g_ym_album_q[YM_ALBUM_Q_CAP][4096];
static int g_ym_album_head = 0, g_ym_album_tail = 0;

static void ym_push_album(const char *s, size_t n) {
    AcquireSRWLockExclusive(&g_ym_lock);
    int next = (g_ym_album_tail + 1) % YM_ALBUM_Q_CAP;
    if (next != g_ym_album_head) {
        size_t c = (n < sizeof(g_ym_album_q[0]) - 1) ? n : sizeof(g_ym_album_q[0]) - 1;
        if (c > 0) memcpy(g_ym_album_q[g_ym_album_tail], s, c);
        g_ym_album_q[g_ym_album_tail][c] = '\0';
        g_ym_album_tail = next;
    }
    ReleaseSRWLockExclusive(&g_ym_lock);
}

#define YM_TR_Q_CAP 32
static char g_ym_tr_q[YM_TR_Q_CAP][2048];
static int g_ym_tr_head = 0, g_ym_tr_tail = 0;

static char g_ym_uid[64];
static char g_ym_user[256];
static char g_ym_token[512];
static volatile LONG g_ym_anti_censor = 0;
static volatile LONG g_ym_data_saver = 0;
static bool g_ym_loaded = false;

static void ym_set_buf(char *dst, size_t *dst_len, size_t cap, const char *s, size_t n) {
    AcquireSRWLockExclusive(&g_ym_lock);
    size_t c = (n < cap - 1) ? n : cap - 1;
    if (c > 0) memcpy(dst, s, c);
    dst[c] = '\0';
    *dst_len = c;
    ReleaseSRWLockExclusive(&g_ym_lock);
}

static void ym_push_track(const char *s, size_t n) {
    AcquireSRWLockExclusive(&g_ym_lock);
    int next = (g_ym_tr_tail + 1) % YM_TR_Q_CAP;
    if (next != g_ym_tr_head) {
        size_t c = (n < sizeof(g_ym_tr_q[0]) - 1) ? n : sizeof(g_ym_tr_q[0]) - 1;
        if (c > 0) memcpy(g_ym_tr_q[g_ym_tr_tail], s, c);
        g_ym_tr_q[g_ym_tr_tail][c] = '\0';
        g_ym_tr_tail = next;
    }
    ReleaseSRWLockExclusive(&g_ym_lock);
}

uint64_t bl_ym_result(int32_t what, uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    uint64_t n = 0;
    AcquireSRWLockExclusive(&g_ym_lock);
    if (what == 53) {
        if (g_ym_tr_head != g_ym_tr_tail) {
            const char *s = g_ym_tr_q[g_ym_tr_head];
            size_t len = strlen(s);
            n = (len < cap) ? (uint64_t)len : cap;
            if (n > 0) memcpy(out, s, (size_t)n);
            g_ym_tr_head = (g_ym_tr_head + 1) % YM_TR_Q_CAP;
        }
    } else if (what == 59) {
        if (g_ym_album_head != g_ym_album_tail) {
            const char *s = g_ym_album_q[g_ym_album_head];
            size_t len = strlen(s);
            n = (len < cap) ? (uint64_t)len : cap;
            if (n > 0) memcpy(out, s, (size_t)n);
            g_ym_album_head = (g_ym_album_head + 1) % YM_ALBUM_Q_CAP;
        }
    } else {
        char *src = NULL;
        size_t *slen = NULL;
        if (what == 51) { src = g_ym_sync_res; slen = &g_ym_sync_len; }
        else if (what == 52) { src = g_ym_pl_res; slen = &g_ym_pl_len; }
        else if (what == 54) { src = g_ym_wave_res; slen = &g_ym_wave_len; }
        else if (what == 55) { src = g_ym_lrc_res; slen = &g_ym_lrc_len; }
        else if (what == 56) { src = g_ym_search_res; slen = &g_ym_search_len; }
        else if (what == 57) { src = g_ym_upd_res; slen = &g_ym_upd_len; }
        else if (what == 58) { src = g_ym_artist_res; slen = &g_ym_artist_len; }
        if (src && slen && *slen > 0) {
            n = (*slen < cap) ? (uint64_t)*slen : cap;
            memcpy(out, src, (size_t)n);
            *slen = 0;
        }
    }
    ReleaseSRWLockExclusive(&g_ym_lock);
    return n;
}

// ---- Pure-C SHA-256 + HMAC-SHA256 + Base64 (no extra linker libs on Windows)

static uint32_t sha_rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

static void sha256_transform(uint32_t state[8], const uint8_t block[64]) {
    static const uint32_t k[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    };
    uint32_t w[64];
    for (int i = 0; i < 16; i++) {
        w[i] = ((uint32_t)block[i*4] << 24) | ((uint32_t)block[i*4+1] << 16) |
               ((uint32_t)block[i*4+2] << 8) | (uint32_t)block[i*4+3];
    }
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = sha_rotr(w[i-15], 7) ^ sha_rotr(w[i-15], 18) ^ (w[i-15] >> 3);
        uint32_t s1 = sha_rotr(w[i-2], 17) ^ sha_rotr(w[i-2], 19) ^ (w[i-2] >> 10);
        w[i] = w[i-16] + s0 + w[i-7] + s1;
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = sha_rotr(e, 6) ^ sha_rotr(e, 11) ^ sha_rotr(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = h + S1 + ch + k[i] + w[i];
        uint32_t S0 = sha_rotr(a, 2) ^ sha_rotr(a, 13) ^ sha_rotr(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
}

static void sha256_bytes(const uint8_t *data, size_t len, uint8_t out[32]) {
    uint32_t state[8] = {
        0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
        0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
    };
    uint8_t buf[64];
    size_t i = 0;
    while (len - i >= 64) { sha256_transform(state, data + i); i += 64; }
    size_t rem = len - i;
    memset(buf, 0, sizeof(buf));
    if (rem > 0) memcpy(buf, data + i, rem);
    buf[rem] = 0x80;
    if (rem >= 56) { sha256_transform(state, buf); memset(buf, 0, sizeof(buf)); }
    uint64_t bits = (uint64_t)len * 8;
    for (int j = 0; j < 8; j++) buf[63 - j] = (uint8_t)(bits >> (j * 8));
    sha256_transform(state, buf);
    for (int j = 0; j < 8; j++) {
        out[j*4]   = (uint8_t)(state[j] >> 24);
        out[j*4+1] = (uint8_t)(state[j] >> 16);
        out[j*4+2] = (uint8_t)(state[j] >> 8);
        out[j*4+3] = (uint8_t)(state[j]);
    }
}

static void hmac_sha256_b64(const char *key, const char *msg, char *out, size_t cap) {
    out[0] = '\0';
    size_t klen = strlen(key), mlen = strlen(msg);
    uint8_t kpad[64];
    memset(kpad, 0, sizeof(kpad));
    if (klen > 64) sha256_bytes((const uint8_t *)key, klen, kpad);
    else memcpy(kpad, key, klen);

    uint8_t *inner = (uint8_t *)malloc(64 + mlen);
    if (!inner) return;
    for (int i = 0; i < 64; i++) inner[i] = kpad[i] ^ 0x36;
    if (mlen > 0) memcpy(inner + 64, msg, mlen);
    uint8_t ih[32];
    sha256_bytes(inner, 64 + mlen, ih);
    free(inner);

    uint8_t outer[64 + 32];
    for (int i = 0; i < 64; i++) outer[i] = kpad[i] ^ 0x5c;
    memcpy(outer + 64, ih, 32);
    uint8_t mac[32];
    sha256_bytes(outer, sizeof(outer), mac);

    static const char b64t[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t o = 0;
    for (size_t i = 0; i < 32 && o + 4 < cap; i += 3) {
        uint32_t v = (uint32_t)mac[i] << 16;
        if (i + 1 < 32) v |= (uint32_t)mac[i + 1] << 8;
        if (i + 2 < 32) v |= (uint32_t)mac[i + 2];
        out[o++] = b64t[(v >> 18) & 0x3F];
        out[o++] = b64t[(v >> 12) & 0x3F];
        if (i + 1 < 32) out[o++] = b64t[(v >> 6) & 0x3F];
        if (i + 2 < 32) out[o++] = b64t[v & 0x3F];
    }
    out[o] = '\0';
}

// ---- Directory helpers

static bool ym_appdata_dir(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"APPDATA", base, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bloodPlayer", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    n = GetEnvironmentVariableW(L"USERPROFILE", base, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\AppData\\Roaming\\bloodPlayer", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    return false;
}

static bool ym_offline_dir(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    if (!ym_appdata_dir(base, MAX_PATH)) return false;
    _snwprintf_s(out, cap, _TRUNCATE, L"%s\\offline", base);
    CreateDirectoryW(out, NULL);
    return true;
}

static bool ym_lyrics_cache_dir(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    if (!ym_appdata_dir(base, MAX_PATH)) return false;
    _snwprintf_s(out, cap, _TRUNCATE, L"%s\\lyrics_cache", base);
    CreateDirectoryW(out, NULL);
    return true;
}

static bool ym_cache_root(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH - 32);
    if (n > 0 && n < MAX_PATH - 32) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bloodPlayer", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    n = GetTempPathW(MAX_PATH - 32, base);
    if (n > 0 && n < MAX_PATH - 32) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%sbloodPlayer", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    return false;
}

static bool ym_cache_dir(wchar_t *out, size_t cap) {
    wchar_t root[MAX_PATH];
    if (!ym_cache_root(root, MAX_PATH)) return false;
    _snwprintf_s(out, cap, _TRUNCATE, L"%s\\streams", root);
    CreateDirectoryW(out, NULL);
    return true;
}

static int64_t ym_dir_size_w(const wchar_t *dir) {
    wchar_t pat[MAX_PATH];
    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\*", dir);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pat, &fd);
    if (h == INVALID_HANDLE_VALUE) return 0;
    int64_t total = 0;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        wchar_t full[MAX_PATH];
        _snwprintf_s(full, MAX_PATH, _TRUNCATE, L"%s\\%s", dir, fd.cFileName);
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            total += ym_dir_size_w(full);
        } else {
            total += ((int64_t)fd.nFileSizeHigh << 32) | (int64_t)fd.nFileSizeLow;
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return total;
}

static void ym_clear_dir_w(const wchar_t *dir) {
    wchar_t pat[MAX_PATH];
    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\*", dir);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pat, &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        wchar_t full[MAX_PATH];
        _snwprintf_s(full, MAX_PATH, _TRUNCATE, L"%s\\%s", dir, fd.cFileName);
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            ym_clear_dir_w(full);
            RemoveDirectoryW(full);
        } else {
            DeleteFileW(full);
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
}

static bool ym_file_nonempty_w(const wchar_t *path) {
    WIN32_FILE_ATTRIBUTE_DATA fad;
    return GetFileAttributesExW(path, GetFileExInfoStandard, &fad) && (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0);
}

static uint64_t fnv1a_64(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        h ^= (uint64_t)(*p);
        h *= 1099511628211ULL;
    }
    return h;
}

static void ym_load_token(void) {
    if (g_ym_loaded) return;
    g_ym_loaded = true;
    wchar_t dir[MAX_PATH];
    if (!ym_appdata_dir(dir, MAX_PATH)) return;
    wchar_t path[MAX_PATH];
    _snwprintf_s(path, MAX_PATH, _TRUNCATE, L"%s\\ym_token.dat", dir);
    FILE *f = _wfopen(path, L"rb");
    if (!f) return;
    size_t n = fread(g_ym_token, 1, sizeof(g_ym_token) - 1, f);
    fclose(f);
    while (n > 0 && (g_ym_token[n - 1] == '\r' || g_ym_token[n - 1] == '\n' || g_ym_token[n - 1] == ' ')) n--;
    g_ym_token[n] = '\0';
}

static int ym_hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static void ym_percent_decode_inplace(char *s) {
    char *r = s, *w = s;
    while (*r) {
        if (*r == '%' && r[1] && r[2]) {
            int hi = ym_hex_val(r[1]), lo = ym_hex_val(r[2]);
            if (hi >= 0 && lo >= 0) {
                *w++ = (char)((hi << 4) | lo);
                r += 3;
                continue;
            }
        }
        *w++ = *r++;
    }
    *w = '\0';
}

static const char *ym_strcasestr_local(const char *hay, const char *needle) {
    if (!hay || !needle || !*needle) return hay;
    size_t nlen = strlen(needle);
    for (const char *p = hay; *p; p++) {
        if (_strnicmp(p, needle, nlen) == 0) return p;
    }
    return NULL;
}

static int ym_is_token_char(unsigned char c) {
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
           c == '_' || c == '-' || c == '.';
}

static void ym_extract_token(const char *raw, size_t len, char *out, size_t cap) {
    out[0] = '\0';
    if (!raw || len == 0 || cap == 0) return;
    char *tmp = (char *)malloc(len + 1);
    if (!tmp) return;
    memcpy(tmp, raw, len);
    tmp[len] = '\0';

    for (int pass = 0; pass < 2; pass++) {
        if (strchr(tmp, '%')) ym_percent_decode_inplace(tmp);
    }

    char *s = tmp;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n' || *s == '"' || *s == '\'' || *s == '`') s++;
    size_t sl = strlen(s);
    while (sl > 0 && (s[sl - 1] == ' ' || s[sl - 1] == '\t' || s[sl - 1] == '\r' || s[sl - 1] == '\n' ||
                      s[sl - 1] == '"' || s[sl - 1] == '\'' || s[sl - 1] == '`')) s[--sl] = '\0';

    const char *at = ym_strcasestr_local(s, "access_token=");
    if (at) {
        s = (char *)(at + 13);
    } else {
        const char *tk = ym_strcasestr_local(s, "token=");
        if (tk && (tk == s || tk[-1] == '?' || tk[-1] == '&' || tk[-1] == '#')) {
            s = (char *)(tk + 6);
        }
    }
    if (at || strchr(s, '&') || strchr(s, '#') || strchr(s, '?')) {
        for (char *p = s; *p; p++) {
            if (*p == '&' || *p == '#' || *p == '?' || *p == '"' || *p == '\'' ||
                *p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') {
                *p = '\0';
                break;
            }
        }
    }

    if (_strnicmp(s, "OAuth ", 6) == 0) s += 6;
    else if (_strnicmp(s, "Bearer ", 7) == 0) s += 7;

    const char *y0 = strstr(s, "y0_");
    if (y0) {
        size_t o = 0;
        for (const unsigned char *p = (const unsigned char *)y0;
             *p && o + 1 < cap && ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') || (*p >= '0' && *p <= '9') || *p == '_' || *p == '-');
             p++) {
            out[o++] = (char)*p;
        }
        out[o] = '\0';
        free(tmp);
        return;
    }

    size_t o = 0;
    for (const unsigned char *p = (const unsigned char *)s; *p && o + 1 < cap; p++) {
        if (ym_is_token_char(*p)) out[o++] = (char)*p;
    }
    out[o] = '\0';
    free(tmp);
}

static wchar_t *ym_utf8_to_wide(const char *s, size_t n) {
    int need = MultiByteToWideChar(CP_UTF8, 0, s, (int)n, NULL, 0);
    if (need <= 0) return NULL;
    wchar_t *w = (wchar_t *)malloc(((size_t)need + 1) * sizeof(wchar_t));
    if (!w) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, s, (int)n, w, need);
    w[need] = L'\0';
    return w;
}

static DWORD ym_run_hidden(wchar_t *cmd) {
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        return (DWORD)-1;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD ec = 1;
    GetExitCodeProcess(pi.hProcess, &ec);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return ec;
}

static bool ym_curl_to_file_client(const char *url, const char *auth_tok, const char *client_hdr, const char *post_body, const wchar_t *dst) {
    wchar_t sysdir[MAX_PATH];
    DWORD sn = GetSystemDirectoryW(sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(sysdir, MAX_PATH, L"C:\\Windows\\System32");
    wchar_t *wurl = ym_utf8_to_wide(url, strlen(url));
    if (!wurl) return false;
    wchar_t *wtok = (auth_tok && auth_tok[0]) ? ym_utf8_to_wide(auth_tok, strlen(auth_tok)) : NULL;
    wchar_t *wbody = (post_body && post_body[0]) ? ym_utf8_to_wide(post_body, strlen(post_body)) : NULL;
    const char *cl = (client_hdr && client_hdr[0]) ? client_hdr : "YandexMusicAndroid/24023621";
    wchar_t *wcl = ym_utf8_to_wide(cl, strlen(cl));

    wchar_t cmd[8192];
    if (wtok && wbody) {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 30 -H \"Authorization: OAuth %s\" -H \"X-Yandex-Music-Client: %s\" -X POST -d \"%s\" -o \"%s\" \"%s\"",
            sysdir, wtok, wcl ? wcl : L"YandexMusicAndroid/24023621", wbody, dst, wurl);
    } else if (wtok) {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 30 -H \"Authorization: OAuth %s\" -H \"X-Yandex-Music-Client: %s\" -o \"%s\" \"%s\"",
            sysdir, wtok, wcl ? wcl : L"YandexMusicAndroid/24023621", dst, wurl);
    } else {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 60 -o \"%s\" \"%s\"",
            sysdir, dst, wurl);
    }
    free(wurl); free(wtok); free(wbody); free(wcl);
    return ym_run_hidden(cmd) == 0;
}

static bool ym_curl_to_file(const char *url, const char *auth_tok, const char *post_body, const wchar_t *dst) {
    return ym_curl_to_file_client(url, auth_tok, NULL, post_body, dst);
}

static char *ym_read_file_all(const wchar_t *path, size_t *out_len) {
    FILE *f = _wfopen(path, L"rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    if (sz <= 0 || sz > 32 * 1024 * 1024) { fclose(f); return NULL; }
    fseek(f, 0, SEEK_SET);
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t got = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[got] = '\0';
    if (out_len) *out_len = got;
    return buf;
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static bool parse_hex4(const char *p, uint32_t *out) {
    int h0 = hex_val(p[0]), h1 = hex_val(p[1]), h2 = hex_val(p[2]), h3 = hex_val(p[3]);
    if (h0 < 0 || h1 < 0 || h2 < 0 || h3 < 0) return false;
    *out = (uint32_t)((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
    return true;
}

static void append_utf8(char *out, size_t *o, size_t cap, uint32_t cp) {
    if (cp < 0x80) {
        if (*o + 1 < cap) out[(*o)++] = (char)cp;
    } else if (cp < 0x800) {
        if (*o + 2 < cap) {
            out[(*o)++] = (char)(0xC0 | (cp >> 6));
            out[(*o)++] = (char)(0x80 | (cp & 0x3F));
        }
    } else if (cp < 0x10000) {
        if (*o + 3 < cap) {
            out[(*o)++] = (char)(0xE0 | (cp >> 12));
            out[(*o)++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[(*o)++] = (char)(0x80 | (cp & 0x3F));
        }
    } else if (cp <= 0x10FFFF) {
        if (*o + 4 < cap) {
            out[(*o)++] = (char)(0xF0 | (cp >> 18));
            out[(*o)++] = (char)(0x80 | ((cp >> 12) & 0x3F));
            out[(*o)++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            out[(*o)++] = (char)(0x80 | (cp & 0x3F));
        }
    }
}

static void trim_incomplete_utf8(char *out, size_t *o) {
    size_t n = *o;
    if (n == 0) return;
    size_t back = 0;
    while (back < n && ((unsigned char)out[n - 1 - back] & 0xC0) == 0x80) back++;
    if (back == n) { *o = 0; return; }
    unsigned char lead = (unsigned char)out[n - 1 - back];
    size_t need = 1;
    if ((lead & 0xE0) == 0xC0) need = 2;
    else if ((lead & 0xF0) == 0xE0) need = 3;
    else if ((lead & 0xF8) == 0xF0) need = 4;
    if (back + 1 < need) *o = n - 1 - back;
}

static const char *json_str(const char *from, const char *key, char *out, size_t cap) {
    out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = from;
    while ((p = strstr(p, pat)) != NULL) {
        p += strlen(pat);
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p != ':') continue;
        p++;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p != '"') return p;
        p++;
        size_t o = 0;
        while (*p && *p != '"' && o < cap - 1) {
            if (*p == '\\' && p[1]) {
                p++;
                if (*p == 'n' || *p == 'r' || *p == 't') { out[o++] = ' '; p++; }
                else if (*p == 'u' && p[1] && p[2] && p[3] && p[4]) {
                    uint32_t cp = 0;
                    if (parse_hex4(p + 1, &cp)) {
                        p += 5;
                        if (cp >= 0xD800 && cp <= 0xDBFF && p[0] == '\\' && p[1] == 'u' && p[2] && p[3] && p[4] && p[5]) {
                            uint32_t lo = 0;
                            if (parse_hex4(p + 2, &lo) && lo >= 0xDC00 && lo <= 0xDFFF) {
                                cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                                p += 6;
                            }
                        }
                        if (cp == '\n' || cp == '\r' || cp == '\t') cp = ' ';
                        append_utf8(out, &o, cap, cp);
                    } else {
                        out[o++] = *p++;
                    }
                } else {
                    out[o++] = *p++;
                }
            } else {
                out[o++] = *p++;
            }
        }
        trim_incomplete_utf8(out, &o);
        out[o] = '\0';
        return (*p == '"') ? p + 1 : p;
    }
    return NULL;
}

static const char *json_num(const char *from, const char *key, char *out, size_t cap) {
    out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = from;
    while ((p = strstr(p, pat)) != NULL) {
        p += strlen(pat);
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p != ':') continue;
        p++;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p == '"') p++;
        size_t o = 0;
        while ((*p >= '0' && *p <= '9') || *p == '-') {
            if (o < cap - 1) out[o++] = *p;
            p++;
        }
        out[o] = '\0';
        return p;
    }
    return NULL;
}

static bool xml_tag(const char *xml, const char *tag, char *out, size_t cap) {
    out[0] = '\0';
    char open_t[64], close_t[64];
    snprintf(open_t, sizeof(open_t), "<%s>", tag);
    snprintf(close_t, sizeof(close_t), "</%s>", tag);
    const char *a = strstr(xml, open_t);
    if (!a) return false;
    a += strlen(open_t);
    const char *b = strstr(a, close_t);
    if (!b || b < a) return false;
    size_t n = (size_t)(b - a);
    if (n >= cap) n = cap - 1;
    memcpy(out, a, n);
    out[n] = '\0';
    return true;
}

static bool md5_hex(const char *data, size_t len, char out_hex[33]) {
    HCRYPTPROV prov = 0;
    HCRYPTHASH hash = 0;
    bool ok = false;
    if (CryptAcquireContextW(&prov, NULL, NULL, PROV_RSA_FULL, CRYPT_VERIFYCONTEXT)) {
        if (CryptCreateHash(prov, CALG_MD5, 0, 0, &hash)) {
            if (CryptHashData(hash, (const BYTE *)data, (DWORD)len, 0)) {
                BYTE dig[16];
                DWORD dlen = 16;
                if (CryptGetHashParam(hash, HP_HASHVAL, dig, &dlen, 0)) {
                    static const char hx[] = "0123456789abcdef";
                    for (int i = 0; i < 16; i++) {
                        out_hex[i * 2] = hx[(dig[i] >> 4) & 0xF];
                        out_hex[i * 2 + 1] = hx[dig[i] & 0xF];
                    }
                    out_hex[32] = '\0';
                    ok = true;
                }
            }
            CryptDestroyHash(hash);
        }
        CryptReleaseContext(prov, 0);
    }
    return ok;
}

static void url_encode_utf8(const char *in, char *out, size_t cap) {
    static const char hx[] = "0123456789ABCDEF";
    size_t o = 0;
    for (size_t i = 0; in[i] && o + 4 < cap; i++) {
        unsigned char c = (unsigned char)in[i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || c == '.' || c == '~') {
            out[o++] = (char)c;
        } else {
            out[o++] = '%';
            out[o++] = hx[(c >> 4) & 0xF];
            out[o++] = hx[c & 0xF];
        }
    }
    out[o] = '\0';
}

static void format_cover_url_size(const char *cover_uri, const char *size_str, char *out, size_t cap) {
    out[0] = '\0';
    if (!cover_uri || !cover_uri[0]) return;
    char tmp[512];
    const char *pct = strstr(cover_uri, "%%");
    if (pct) {
        size_t pre = (size_t)(pct - cover_uri);
        if (pre >= sizeof(tmp) - 24) return;
        memcpy(tmp, cover_uri, pre);
        snprintf(tmp + pre, sizeof(tmp) - pre, "%s%s", size_str, pct + 2);
    } else {
        strncpy(tmp, cover_uri, sizeof(tmp) - 1);
        tmp[sizeof(tmp) - 1] = '\0';
    }
    snprintf(out, cap, "https://%s", tmp);
}

static void format_cover_url(const char *cover_uri, char *out, size_t cap) {
    format_cover_url_size(cover_uri, g_ym_data_saver ? "200x200" : "400x400", out, cap);
}

static const char *find_obj_end(const char *open_brace, const char *limit) {
    int depth = 0;
    bool in_str = false, esc = false;
    for (const char *q = open_brace; q < limit && *q; q++) {
        if (in_str) {
            if (esc) esc = false;
            else if (*q == '\\') esc = true;
            else if (*q == '"') in_str = false;
        } else {
            if (*q == '"') in_str = true;
            else if (*q == '{') depth++;
            else if (*q == '}') {
                depth--;
                if (depth == 0) return q + 1;
            }
        }
    }
    return limit;
}

static const char *find_top_key(const char *obj_open_brace, const char *limit, const char *key) {
    if (!obj_open_brace || *obj_open_brace != '{') return NULL;
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    size_t plen = strlen(pat);
    int depth = 0;
    bool in_str = false, esc = false;
    for (const char *q = obj_open_brace; q < limit && *q; q++) {
        if (in_str) {
            if (esc) esc = false;
            else if (*q == '\\') esc = true;
            else if (*q == '"') in_str = false;
            continue;
        }
        if (*q == '"') {
            if (depth == 1 && (size_t)(limit - q) >= plen && strncmp(q, pat, plen) == 0) {
                const char *after = q + plen;
                while (after < limit && (*after == ' ' || *after == '\t' || *after == '\r' || *after == '\n')) after++;
                if (after < limit && *after == ':') {
                    after++;
                    while (after < limit && (*after == ' ' || *after == '\t' || *after == '\r' || *after == '\n')) after++;
                    return after;
                }
            }
            in_str = true;
        } else if (*q == '{' || *q == '[') {
            depth++;
        } else if (*q == '}' || *q == ']') {
            depth--;
            if (depth <= 0) break;
        }
    }
    return NULL;
}

static bool range_has_explicit(const char *start, const char *end) {
    const char *cw = strstr(start, "\"contentWarning\"");
    if (cw && cw < end) {
        char val[64];
        json_str(cw, "contentWarning", val, sizeof(val));
        if (_stricmp(val, "explicit") == 0) return true;
    }
    const char *ds = strstr(start, "\"disclaimers\"");
    if (ds && ds < end) {
        const char *br = strchr(ds, ']');
        const char *de = (br && br < end) ? br : end;
        const char *ev = strstr(ds, "\"explicit\"");
        if (ev && ev < de) return true;
    }
    const char *ex = strstr(start, "\"explicit\":true");
    if (ex && ex < end) return true;
    const char *ex2 = strstr(start, "\"explicit\": true");
    if (ex2 && ex2 < end) return true;
    return false;
}

static bool range_has_lossless(const char *start, const char *end) {
    const char *keys[4] = { "\"availableForOptions\"", "\"derivedQuality\"", "\"bestQuality\"", "\"availableQuality\"" };
    for (int i = 0; i < 4; i++) {
        const char *q = strstr(start, keys[i]);
        if (q && q < end) {
            const char *lim = (q + 256 < end) ? (q + 256) : end;
            const char *l = strstr(q, "lossless");
            if (l && l < lim) return true;
            const char *fl = strstr(q, "flac");
            if (fl && fl < lim) return true;
        }
    }
    return false;
}

// Writes `id\ttitle\tartist\tdurationMs\tcoverUrl\texplicit\tlossless\tartistCoverUrl\tartistId\talbumId\talbumTitle\n`.
static void write_tracks_tsv(const char *json, FILE *out_tsv) {
    const char *p = json;
    while ((p = strstr(p, "\"realId\"")) != NULL) {
        const char *next_tr = strstr(p + 8, "\"realId\"");
        const char *end = next_tr ? next_tr : (p + strlen(p));
        const char *obj_start = (p - json > 256) ? (p - 256) : json;
        const char *brace = p;
        while (brace > obj_start && *brace != '{') brace--;

        char id[64], title[512], artist[256], dur[64], cover[512], artist_cover[512], artist_id[64], album_id[64], album_title[512];
        id[0] = title[0] = artist[0] = dur[0] = cover[0] = artist_cover[0] = artist_id[0] = album_id[0] = album_title[0] = '\0';
        json_num(p, "realId", id, sizeof(id));
        if (!id[0]) json_num(brace, "id", id, sizeof(id));

        const char *tp = strstr(p, "\"title\"");
        if (tp && tp < end) json_str(tp, "title", title, sizeof(title));
        const char *ar = strstr(p, "\"artists\"");
        if (ar && ar < end) {
            const char *al = strstr(ar, "\"albums\"");
            const char *ar_end = (al && al < end) ? al : end;
            json_num(ar, "id", artist_id, sizeof(artist_id));
            json_str(ar, "name", artist, sizeof(artist));
            const char *ac = strstr(ar, "\"cover\"");
            if (ac && ac < ar_end) {
                const char *au = strstr(ac, "\"uri\"");
                if (au && au < ar_end) json_str(au, "uri", artist_cover, sizeof(artist_cover));
            }
            if (al && al < end) {
                const char *al_id = strstr(al, "\"id\"");
                if (al_id && al_id < end) json_num(al_id, "id", album_id, sizeof(album_id));
                const char *al_t = strstr(al, "\"title\"");
                if (al_t && al_t < end) json_str(al_t, "title", album_title, sizeof(album_title));
            }
        }
        const char *du = strstr(p, "\"durationMs\"");
        if (du && du < end) json_num(du, "durationMs", dur, sizeof(dur));
        const char *cv = strstr(p, "\"coverUri\"");
        if (cv && cv < end) json_str(cv, "coverUri", cover, sizeof(cover));
        if (!cover[0]) {
            const char *og = strstr(brace, "\"ogImage\"");
            if (og && og < end) json_str(og, "ogImage", cover, sizeof(cover));
        }
        if (!cover[0]) {
            const char *sub = strstr(p, "\"substituted\"");
            if (sub && sub < end) {
                const char *sub_brace = strchr(sub, '{');
                if (sub_brace) {
                    const char *sub_end = find_obj_end(sub_brace, p + strlen(p));
                    const char *scv = strstr(sub_brace, "\"coverUri\"");
                    if (scv && scv < sub_end) json_str(scv, "coverUri", cover, sizeof(cover));
                    if (!cover[0]) {
                        const char *sog = strstr(sub_brace, "\"ogImage\"");
                        if (sog && sog < sub_end) json_str(sog, "ogImage", cover, sizeof(cover));
                    }
                }
            }
        }

        int is_explicit = range_has_explicit(brace, end) ? 1 : 0;
        int is_lossless = range_has_lossless(brace, end) ? 1 : 0;

        if (id[0] && title[0] && dur[0] && strcmp(dur, "0") != 0) {
            char curl[600], acurl[600];
            format_cover_url(cover, curl, sizeof(curl));
            format_cover_url(artist_cover, acurl, sizeof(acurl));
            fprintf(out_tsv, "%s\t%s\t%s\t%s\t%s\t%d\t%d\t%s\t%s\t%s\t%s\n", id, title, artist, dur, curl, is_explicit, is_lossless, acurl, artist_id, album_id, album_title);
        }
        p += 8;
    }
}

static bool ym_ensure_account(const wchar_t *cache_dir) {
    if (g_ym_uid[0]) return true;
    wchar_t tmp[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_status.json", cache_dir);
    if (!ym_curl_to_file("https://api.music.yandex.net/account/status", g_ym_token, NULL, tmp)) return false;
    size_t len = 0;
    char *js = ym_read_file_all(tmp, &len);
    DeleteFileW(tmp);
    if (!js) return false;
    json_num(js, "uid", g_ym_uid, sizeof(g_ym_uid));
    json_str(js, "displayName", g_ym_user, sizeof(g_ym_user));
    if (!g_ym_user[0]) json_str(js, "login", g_ym_user, sizeof(g_ym_user));
    free(js);
    return g_ym_uid[0] != '\0';
}

static bool ym_valid_image_file_w(const wchar_t *path) {
    if (!path || !path[0]) return false;
    FILE *f = _wfopen(path, L"rb");
    if (!f) return false;
    uint8_t hdr[12];
    size_t got = fread(hdr, 1, sizeof(hdr), f);
    fclose(f);
    bool ok = false;
    if (got >= 4) {
        if (hdr[0] == 0xFF && hdr[1] == 0xD8 && hdr[2] == 0xFF) ok = true; // JPEG
        else if (hdr[0] == 0x89 && hdr[1] == 0x50 && hdr[2] == 0x4E && hdr[3] == 0x47) ok = true; // PNG
        else if (got >= 12 && memcmp(hdr, "RIFF", 4) == 0 && memcmp(hdr + 8, "WEBP", 4) == 0) ok = true; // WebP
    }
    if (!ok) DeleteFileW(path);
    return ok;
}

typedef struct YmCovItem { char key[96]; char fname[96]; char url[512]; } YmCovItem;
typedef struct YmCovBatch {
    YmCovItem *items;
    int count;
    int cap;
    volatile LONG next;
    wchar_t cache_dir[MAX_PATH];
} YmCovBatch;

static bool ym_batch_push(YmCovBatch *b, const char *key, const char *fname, const char *url) {
    if (!b || b->count >= 4000) return false;
    if (b->count >= b->cap) {
        int ncap = (b->cap < 64) ? 64 : b->cap * 2;
        if (ncap > 4000) ncap = 4000;
        YmCovItem *ni = (YmCovItem *)realloc(b->items, (size_t)ncap * sizeof(YmCovItem));
        if (!ni) return false;
        b->items = ni;
        b->cap = ncap;
    }
    YmCovItem *it = &b->items[b->count++];
    memset(it, 0, sizeof(*it));
    snprintf(it->key, sizeof(it->key), "%s", key);
    snprintf(it->fname, sizeof(it->fname), "%s", fname);
    strncpy(it->url, url, sizeof(it->url) - 1);
    return true;
}

static bool ym_batch_has_key(const YmCovBatch *b, const char *key) {
    for (int i = 0; i < b->count; i++) {
        if (strcmp(b->items[i].key, key) == 0) return true;
    }
    return false;
}

static bool ym_batch_has_url(const YmCovBatch *b, const char *url) {
    for (int i = 0; i < b->count; i++) {
        if (strcmp(b->items[i].url, url) == 0) return true;
    }
    return false;
}

static DWORD WINAPI ym_cov_worker(LPVOID param) {
    YmCovBatch *b = (YmCovBatch *)param;
    for (;;) {
        LONG i = InterlockedIncrement(&b->next) - 1;
        if (i >= b->count) break;
        wchar_t *wfname = ym_utf8_to_wide(b->items[i].fname, strlen(b->items[i].fname));
        if (!wfname) continue;
        wchar_t dst[MAX_PATH];
        _snwprintf_s(dst, MAX_PATH, _TRUNCATE, L"%s\\%s", b->cache_dir, wfname);
        if (strncmp(b->items[i].fname, "ym_c_", 5) == 0) {
            wchar_t off_dir[MAX_PATH], off_dst[MAX_PATH];
            if (ym_offline_dir(off_dir, MAX_PATH)) {
                _snwprintf_s(off_dst, MAX_PATH, _TRUNCATE, L"%s\\%s", off_dir, wfname);
                if (ym_valid_image_file_w(off_dst)) {
                    free(wfname);
                    char dst_u8[MAX_PATH * 3];
                    int dl = WideCharToMultiByte(CP_UTF8, 0, off_dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
                    if (dl > 1) {
                        char msg[1024];
                        int mn = snprintf(msg, sizeof(msg), "%s\nfile:%s", b->items[i].key, dst_u8);
                        if (mn > 0) bl_push_thumb_ext(msg, (size_t)mn);
                    }
                    continue;
                }
            }
        }
        free(wfname);
        bool ok = ym_valid_image_file_w(dst);
        if (!ok) {
            wchar_t tmp[MAX_PATH];
            _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s.tmp", dst);
            if (ym_curl_to_file(b->items[i].url, NULL, NULL, tmp) && ym_valid_image_file_w(tmp)) {
                if (MoveFileExW(tmp, dst, MOVEFILE_REPLACE_EXISTING)) {
                    ok = true;
                } else {
                    DeleteFileW(tmp);
                }
            } else {
                DeleteFileW(tmp);
            }
        }
        if (ok) {
            char dst_u8[MAX_PATH * 3];
            int dl = WideCharToMultiByte(CP_UTF8, 0, dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
            if (dl > 1) {
                char msg[1024];
                int mn = snprintf(msg, sizeof(msg), "%s\nfile:%s", b->items[i].key, dst_u8);
                if (mn > 0) bl_push_thumb_ext(msg, (size_t)mn);
            }
        }
    }
    return 0;
}

static DWORD WINAPI ym_cov_thread(LPVOID param) {
    wchar_t *tsv = (wchar_t *)param;
    FILE *f = _wfopen(tsv, L"rb");
    if (!f) { free(tsv); return 0; }
    YmCovBatch *b = (YmCovBatch *)calloc(1, sizeof(YmCovBatch));
    YmCovBatch *ar_b = (YmCovBatch *)calloc(1, sizeof(YmCovBatch));
    if (!b || !ar_b) {
        if (b) free(b);
        if (ar_b) free(ar_b);
        fclose(f); free(tsv); return 0;
    }
    ym_cache_dir(b->cache_dir, MAX_PATH);
    char line[2560];
    while (fgets(line, sizeof(line), f)) {
        size_t ll = strlen(line);
        while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = '\0';
        char *cols[8] = {0};
        int nc = 0;
        char *p = line;
        cols[nc++] = p;
        while (*p && nc < 8) { if (*p == '\t') { *p = '\0'; cols[nc++] = p + 1; } p++; }
        if (nc >= 5 && cols[0] && cols[0][0] && cols[4] && strncmp(cols[4], "https://", 8) == 0 && b->count < 4000) {
            char key[96], fname[96];
            snprintf(key, sizeof(key), "ym:%s", cols[0]);
            snprintf(fname, sizeof(fname), "ym_c_%s.jpg", cols[0]);
            if (!ym_batch_has_key(b, key)) {
                ym_batch_push(b, key, fname, cols[4]);
            }
        }
        if (nc >= 8 && cols[0] && cols[0][0] && cols[7] && strncmp(cols[7], "https://", 8) == 0 && ar_b->count < 40) {
            if (!ym_batch_has_url(ar_b, cols[7])) {
                char key[96], fname[96];
                snprintf(key, sizeof(key), "ym:ar:%s", cols[0]);
                snprintf(fname, sizeof(fname), "ym_ar_%s.jpg", cols[0]);
                ym_batch_push(ar_b, key, fname, cols[7]);
            }
        }
    }
    fclose(f);
    free(tsv);
    for (int i = 0; i < ar_b->count; i++) {
        ym_batch_push(b, ar_b->items[i].key, ar_b->items[i].fname, ar_b->items[i].url);
    }
    free(ar_b->items);
    free(ar_b);
    if (b->count > 0) {
        HANDLE th[8];
        int spawned = 0;
        int want = (b->count < 8) ? b->count : 8;
        for (int i = 0; i < want; i++) {
            th[spawned] = CreateThread(NULL, 0, ym_cov_worker, b, 0, NULL);
            if (th[spawned]) spawned++;
        }
        if (spawned > 0) {
            WaitForMultipleObjects((DWORD)spawned, th, TRUE, INFINITE);
            for (int i = 0; i < spawned; i++) CloseHandle(th[i]);
        }
    }
    free(b->items);
    free(b);
    return 0;
}

static void ym_spawn_covers(const wchar_t *tsv_path) {
    wchar_t *copy = (wchar_t *)calloc(MAX_PATH, sizeof(wchar_t));
    if (!copy) return;
    wcsncpy(copy, tsv_path, MAX_PATH - 1);
    HANDLE th = CreateThread(NULL, 0, ym_cov_thread, copy, 0, NULL);
    if (th) CloseHandle(th);
    else free(copy);
}

static DWORD WINAPI ym_pl_cov_thread(LPVOID param) {
    wchar_t *tsv = (wchar_t *)param;
    FILE *f = _wfopen(tsv, L"rb");
    if (!f) { free(tsv); return 0; }
    YmCovBatch *b = (YmCovBatch *)calloc(1, sizeof(YmCovBatch));
    if (!b) { fclose(f); free(tsv); return 0; }
    ym_cache_dir(b->cache_dir, MAX_PATH);
    char line[2048];
    while (b->count < 200 && fgets(line, sizeof(line), f)) {
        size_t ll = strlen(line);
        while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = '\0';
        char *cols[4] = {0};
        int nc = 0;
        char *p = line;
        cols[nc++] = p;
        while (*p && nc < 4) { if (*p == '\t') { *p = '\0'; cols[nc++] = p + 1; } p++; }
        if (nc >= 4 && cols[0] && cols[0][0] && cols[3] && strncmp(cols[3], "https://", 8) == 0) {
            char key[96], fname[96];
            snprintf(key, sizeof(key), "ym:pl:%s", cols[0]);
            snprintf(fname, sizeof(fname), "ym_pl_%s.jpg", cols[0]);
            ym_batch_push(b, key, fname, cols[3]);
        }
    }
    fclose(f);
    free(tsv);
    if (b->count > 0) {
        HANDLE th[4];
        int spawned = 0;
        int want = (b->count < 4) ? b->count : 4;
        for (int i = 0; i < want; i++) {
            th[spawned] = CreateThread(NULL, 0, ym_cov_worker, b, 0, NULL);
            if (th[spawned]) spawned++;
        }
        if (spawned > 0) {
            WaitForMultipleObjects((DWORD)spawned, th, TRUE, INFINITE);
            for (int i = 0; i < spawned; i++) CloseHandle(th[i]);
        }
    }
    free(b->items);
    free(b);
    return 0;
}

static void ym_spawn_playlist_covers(const wchar_t *pl_tsv_path) {
    wchar_t *copy = (wchar_t *)calloc(MAX_PATH, sizeof(wchar_t));
    if (!copy) return;
    wcsncpy(copy, pl_tsv_path, MAX_PATH - 1);
    HANDLE th = CreateThread(NULL, 0, ym_pl_cov_thread, copy, 0, NULL);
    if (th) CloseHandle(th);
    else free(copy);
}

static volatile LONG g_ym_off_cov_running = 0;

typedef struct YmOffId { char tid[64]; char url[512]; } YmOffId;

static DWORD WINAPI ym_off_cov_thread(LPVOID param) {
    (void)param;
    wchar_t offline_dir[MAX_PATH], cache_dir[MAX_PATH];
    if (!ym_offline_dir(offline_dir, MAX_PATH) || !ym_cache_dir(cache_dir, MAX_PATH)) {
        InterlockedExchange(&g_ym_off_cov_running, 0);
        return 0;
    }
    int cap = 256, count = 0;
    YmOffId *list = (YmOffId *)calloc((size_t)cap, sizeof(YmOffId));
    if (!list) {
        InterlockedExchange(&g_ym_off_cov_running, 0);
        return 0;
    }
    wchar_t pat[MAX_PATH];
    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\ym_*.*", offline_dir);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pat, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
            if (fd.nFileSizeHigh == 0 && fd.nFileSizeLow == 0) continue;
            const wchar_t *name = fd.cFileName;
            if (_wcsnicmp(name, L"ym_", 3) != 0) continue;
            const wchar_t *dot = wcsrchr(name, L'.');
            if (!dot || dot <= name + 3) continue;
            if (_wcsicmp(dot, L".flac") != 0 && _wcsicmp(dot, L".m4a") != 0 && _wcsicmp(dot, L".mp3") != 0) continue;
            size_t id_wlen = (size_t)(dot - (name + 3));
            if (id_wlen == 0 || id_wlen >= 63) continue;
            wchar_t tid_w[64];
            memcpy(tid_w, name + 3, id_wlen * sizeof(wchar_t));
            tid_w[id_wlen] = L'\0';
            char tid[64];
            if (WideCharToMultiByte(CP_UTF8, 0, tid_w, -1, tid, (int)sizeof(tid) - 1, NULL, NULL) <= 1) continue;
            bool dup = false;
            for (int i = 0; i < count; i++) {
                if (strcmp(list[i].tid, tid) == 0) { dup = true; break; }
            }
            if (dup || count >= 4000) continue;
            if (count >= cap) {
                int ncap = cap * 2;
                if (ncap > 4000) ncap = 4000;
                YmOffId *nl = (YmOffId *)realloc(list, (size_t)ncap * sizeof(YmOffId));
                if (!nl) break;
                list = nl;
                cap = ncap;
            }
            memset(&list[count], 0, sizeof(YmOffId));
            strncpy(list[count].tid, tid, sizeof(list[count].tid) - 1);
            count++;
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    if (count == 0) {
        free(list);
        InterlockedExchange(&g_ym_off_cov_running, 0);
        return 0;
    }
    // Scan offline/*.tsv for cover URLs of downloaded tracks
    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\*.tsv", offline_dir);
    h = FindFirstFileW(pat, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
            if (_wcsicmp(fd.cFileName, L"ym_playlists.tsv") == 0) continue;
            wchar_t tsv_path[MAX_PATH];
            _snwprintf_s(tsv_path, MAX_PATH, _TRUNCATE, L"%s\\%s", offline_dir, fd.cFileName);
            FILE *f = _wfopen(tsv_path, L"rb");
            if (!f) continue;
            char line[2560];
            while (fgets(line, sizeof(line), f)) {
                size_t ll = strlen(line);
                while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = '\0';
                char *cols[6] = {0};
                int nc = 0;
                char *p = line;
                cols[nc++] = p;
                while (*p && nc < 6) { if (*p == '\t') { *p = '\0'; cols[nc++] = p + 1; } p++; }
                if (nc >= 5 && cols[0] && cols[0][0] && cols[4] && strncmp(cols[4], "https://", 8) == 0) {
                    for (int i = 0; i < count; i++) {
                        if (!list[i].url[0] && strcmp(list[i].tid, cols[0]) == 0) {
                            strncpy(list[i].url, cols[4], sizeof(list[i].url) - 1);
                            break;
                        }
                    }
                }
            }
            fclose(f);
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    // Fallback: query /tracks for offline tracks still missing a cover URL (handles id != realId)
    ym_load_token();
    if (g_ym_token[0]) {
        int i = 0;
        while (i < count) {
            char body[4096];
            int blen = snprintf(body, sizeof(body), "track-ids=");
            int batch = 0;
            while (i < count && batch < 100 && blen < (int)sizeof(body) - 80) {
                if (!list[i].url[0]) {
                    wchar_t *wtid = ym_utf8_to_wide(list[i].tid, strlen(list[i].tid));
                    bool need = true;
                    if (wtid) {
                        wchar_t off_dst[MAX_PATH], cache_dst[MAX_PATH];
                        _snwprintf_s(off_dst, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", offline_dir, wtid);
                        _snwprintf_s(cache_dst, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", cache_dir, wtid);
                        free(wtid);
                        if (ym_valid_image_file_w(off_dst) || ym_valid_image_file_w(cache_dst)) need = false;
                    }
                    if (need) {
                        if (batch > 0) body[blen++] = ',';
                        blen += snprintf(body + blen, sizeof(body) - (size_t)blen, "%s", list[i].tid);
                        batch++;
                    }
                }
                i++;
            }
            if (batch == 0) continue;
            wchar_t jtmp[MAX_PATH];
            _snwprintf_s(jtmp, MAX_PATH, _TRUNCATE, L"%s\\ym_off_tr.json", cache_dir);
            if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, jtmp)) {
                size_t jlen = 0;
                char *js = ym_read_file_all(jtmp, &jlen);
                DeleteFileW(jtmp);
                if (js) {
                    const char *jp = js;
                    while ((jp = strstr(jp, "\"realId\"")) != NULL) {
                        const char *next_tr = strstr(jp + 8, "\"realId\"");
                        const char *jend = next_tr ? next_tr : (jp + strlen(jp));
                        const char *obj_start = (jp - js > 256) ? (jp - 256) : js;
                        const char *jbrace = jp;
                        while (jbrace > obj_start && *jbrace != '{') jbrace--;
                        char rid[64], oid[64], jcov[512], jurl[600];
                        rid[0] = oid[0] = jcov[0] = jurl[0] = '\0';
                        json_num(jp, "realId", rid, sizeof(rid));
                        json_num(jbrace, "id", oid, sizeof(oid));
                        const char *jcv = strstr(jp, "\"coverUri\"");
                        if (jcv && jcv < jend) json_str(jcv, "coverUri", jcov, sizeof(jcov));
                        if (!jcov[0]) {
                            const char *jog = strstr(jbrace, "\"ogImage\"");
                            if (jog && jog < jend) json_str(jog, "ogImage", jcov, sizeof(jcov));
                        }
                        if (!jcov[0]) {
                            const char *jsub = strstr(jp, "\"substituted\"");
                            if (jsub && jsub < jend) {
                                const char *sb = strchr(jsub, '{');
                                if (sb) {
                                    const char *se = find_obj_end(sb, jp + strlen(jp));
                                    const char *scv = strstr(sb, "\"coverUri\"");
                                    if (scv && scv < se) json_str(scv, "coverUri", jcov, sizeof(jcov));
                                    if (!jcov[0]) {
                                        const char *sog = strstr(sb, "\"ogImage\"");
                                        if (sog && sog < se) json_str(sog, "ogImage", jcov, sizeof(jcov));
                                    }
                                }
                            }
                        }
                        if (jcov[0]) {
                            format_cover_url(jcov, jurl, sizeof(jurl));
                            if (jurl[0]) {
                                for (int k = 0; k < count; k++) {
                                    if (!list[k].url[0] &&
                                        ((oid[0] && strcmp(list[k].tid, oid) == 0) ||
                                         (rid[0] && strcmp(list[k].tid, rid) == 0))) {
                                        strncpy(list[k].url, jurl, sizeof(list[k].url) - 1);
                                    }
                                }
                            }
                        }
                        jp += 8;
                    }
                    free(js);
                }
            }
        }
    }
    YmCovBatch *b = (YmCovBatch *)calloc(1, sizeof(YmCovBatch));
    if (b) {
        wcsncpy(b->cache_dir, offline_dir, MAX_PATH - 1);
        for (int i = 0; i < count; i++) {
            wchar_t *wtid = ym_utf8_to_wide(list[i].tid, strlen(list[i].tid));
            if (!wtid) continue;
            wchar_t off_dst[MAX_PATH], cache_dst[MAX_PATH];
            _snwprintf_s(off_dst, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", offline_dir, wtid);
            _snwprintf_s(cache_dst, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", cache_dir, wtid);
            free(wtid);
            bool have = ym_valid_image_file_w(off_dst);
            if (!have && ym_valid_image_file_w(cache_dst)) {
                if (CopyFileW(cache_dst, off_dst, FALSE)) have = true;
            }
            if (have) {
                char dst_u8[MAX_PATH * 3];
                int dl = WideCharToMultiByte(CP_UTF8, 0, off_dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
                if (dl > 1) {
                    char msg[1024];
                    int mn = snprintf(msg, sizeof(msg), "ym:%s\nfile:%s", list[i].tid, dst_u8);
                    if (mn > 0) bl_push_thumb_ext(msg, (size_t)mn);
                }
            } else if (list[i].url[0]) {
                char key[96], fname[96];
                snprintf(key, sizeof(key), "ym:%s", list[i].tid);
                snprintf(fname, sizeof(fname), "ym_c_%s.jpg", list[i].tid);
                ym_batch_push(b, key, fname, list[i].url);
            }
        }
        if (b->count > 0) {
            HANDLE th[8];
            int spawned = 0;
            int want = (b->count < 8) ? b->count : 8;
            for (int i = 0; i < want; i++) {
                th[spawned] = CreateThread(NULL, 0, ym_cov_worker, b, 0, NULL);
                if (th[spawned]) spawned++;
            }
            if (spawned > 0) {
                WaitForMultipleObjects((DWORD)spawned, th, TRUE, INFINITE);
                for (int i = 0; i < spawned; i++) CloseHandle(th[i]);
            }
        }
        free(b->items);
        free(b);
    }
    free(list);
    InterlockedExchange(&g_ym_off_cov_running, 0);
    return 0;
}

static void ym_spawn_offline_covers(void) {
    if (InterlockedCompareExchange(&g_ym_off_cov_running, 1, 0) != 0) return;
    HANDLE th = CreateThread(NULL, 0, ym_off_cov_thread, NULL, 0, NULL);
    if (th) CloseHandle(th);
    else InterlockedExchange(&g_ym_off_cov_running, 0);
}

static bool ym_find_local_track(const char *tid, wchar_t *out_path, size_t cap, int *out_lossless) {
    wchar_t *wid = ym_utf8_to_wide(tid, strlen(tid));
    if (!wid) return false;
    wchar_t dirs[2][MAX_PATH];
    int nd = 0;
    if (ym_offline_dir(dirs[nd], MAX_PATH)) nd++;
    if (ym_cache_dir(dirs[nd], MAX_PATH)) nd++;
    const wchar_t *exts[3] = { L"flac", L"m4a", L"mp3" };
    for (int d = 0; d < nd; d++) {
        for (int e = 0; e < 3; e++) {
            _snwprintf_s(out_path, cap, _TRUNCATE, L"%s\\ym_%s.%s", dirs[d], wid, exts[e]);
            if (ym_file_nonempty_w(out_path)) {
                if (out_lossless) *out_lossless = (e == 0) ? 1 : 0;
                free(wid);
                return true;
            }
        }
    }
    free(wid);
    return false;
}

static void ym_resolve_explicit_id(const char *tid, const wchar_t *cache_dir, char *out_id, size_t cap, int *out_explicit) {
    strncpy(out_id, tid, cap - 1);
    out_id[cap - 1] = '\0';
    if (!g_ym_anti_censor) return;
    wchar_t *wid = ym_utf8_to_wide(tid, strlen(tid));
    if (!wid) return;
    wchar_t tr_tmp[MAX_PATH];
    _snwprintf_s(tr_tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_meta_%s.json", cache_dir, wid);
    char body[128];
    snprintf(body, sizeof(body), "track-ids=%s", tid);
    if (!ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, tr_tmp)) { free(wid); return; }
    char *js = ym_read_file_all(tr_tmp, NULL);
    DeleteFileW(tr_tmp);
    if (!js) { free(wid); return; }
    if (range_has_explicit(js, js + strlen(js))) {
        if (out_explicit) *out_explicit = 1;
        free(js); free(wid);
        return;
    }
    char title[256], artist[256];
    title[0] = artist[0] = '\0';
    json_str(js, "title", title, sizeof(title));
    const char *ar = strstr(js, "\"artists\"");
    if (ar) json_str(ar, "name", artist, sizeof(artist));
    free(js);
    if (!title[0]) { free(wid); return; }

    char query[512], enc[1536], url[2048];
    snprintf(query, sizeof(query), "%s %s", artist, title);
    url_encode_utf8(query, enc, sizeof(enc));
    snprintf(url, sizeof(url), "https://api.music.yandex.net/search?type=track&text=%s&page=0", enc);
    wchar_t sr_tmp[MAX_PATH];
    _snwprintf_s(sr_tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_ac_%s.json", cache_dir, wid);
    free(wid);
    if (!ym_curl_to_file(url, g_ym_token, NULL, sr_tmp)) return;
    char *sjs = ym_read_file_all(sr_tmp, NULL);
    DeleteFileW(sr_tmp);
    if (!sjs) return;

    const char *p = sjs;
    while ((p = strstr(p, "\"realId\"")) != NULL) {
        const char *nx = strstr(p + 8, "\"realId\"");
        const char *end = nx ? nx : (p + strlen(p));
        const char *obj = (p - sjs > 256) ? (p - 256) : sjs;
        while (obj > sjs && *obj != '{') obj--;
        char cand_id[64], cand_title[256];
        cand_id[0] = cand_title[0] = '\0';
        json_num(p, "realId", cand_id, sizeof(cand_id));
        const char *tp = strstr(p, "\"title\"");
        if (tp && tp < end) json_str(tp, "title", cand_title, sizeof(cand_title));
        if (cand_id[0] && cand_title[0] && _stricmp(cand_title, title) == 0 && range_has_explicit(obj, end)) {
            strncpy(out_id, cand_id, cap - 1);
            out_id[cap - 1] = '\0';
            if (out_explicit) *out_explicit = 1;
            break;
        }
        p += 8;
    }
    free(sjs);
}

static bool ym_download_track_to(const char *tid, const wchar_t *dest_dir, const wchar_t *cache_dir, wchar_t *out_path, size_t out_cap, int *out_lossless, int *out_explicit) {
    char fetch_id[64];
    ym_resolve_explicit_id(tid, cache_dir, fetch_id, sizeof(fetch_id), out_explicit);
    int cached_ll = 0;
    wchar_t existing[MAX_PATH];
    if (ym_find_local_track(fetch_id, existing, MAX_PATH, &cached_ll)) {
        wchar_t off_dir[MAX_PATH];
        if (ym_offline_dir(off_dir, MAX_PATH) && _wcsicmp(dest_dir, off_dir) == 0 && _wcsnicmp(existing, dest_dir, wcslen(dest_dir)) != 0) {
            const wchar_t *dot = wcsrchr(existing, L'.');
            const wchar_t *ext = dot ? dot + 1 : L"mp3";
            wchar_t *wid = ym_utf8_to_wide(tid, strlen(tid));
            if (wid) {
                _snwprintf_s(out_path, out_cap, _TRUNCATE, L"%s\\ym_%s.%s", dest_dir, wid, ext);
                free(wid);
                if (CopyFileW(existing, out_path, FALSE)) {
                    if (out_lossless) *out_lossless = cached_ll;
                    return true;
                }
            }
        }
        wcsncpy(out_path, existing, out_cap - 1);
        out_path[out_cap - 1] = L'\0';
        if (out_lossless) *out_lossless = cached_ll;
        return true;
    }

    wchar_t *wid = ym_utf8_to_wide(tid, strlen(tid));
    if (!wid) return false;

    // 1. Try lossless FLAC via /get-file-info (HMAC-SHA256) — skipped in Data Saver mode
    if (!g_ym_data_saver) {
    long long ts = (long long)time(NULL);
    char sign_raw[256], sign_b64[128], sign_enc[256], fi_url[1024];
    snprintf(sign_raw, sizeof(sign_raw), "%lld%slosslessflacaacmp3raw", ts, fetch_id);
    hmac_sha256_b64("kzqU4XhfCaY6B6JTHODeq5", sign_raw, sign_b64, sizeof(sign_b64));
    url_encode_utf8(sign_b64, sign_enc, sizeof(sign_enc));
    snprintf(fi_url, sizeof(fi_url),
        "https://api.music.yandex.net/get-file-info?ts=%lld&trackId=%s&quality=lossless&codecs=flac,aac,mp3&transports=raw&sign=%s",
        ts, fetch_id, sign_enc);

    wchar_t fi_w[MAX_PATH];
    _snwprintf_s(fi_w, MAX_PATH, _TRUNCATE, L"%s\\ym_fi_%s.json", cache_dir, wid);
    if (ym_curl_to_file_client(fi_url, g_ym_token, "YandexMusicDesktopAppWindows/5.13.2", NULL, fi_w)) {
        char *fi = ym_read_file_all(fi_w, NULL);
        DeleteFileW(fi_w);
        if (fi) {
            char codec[32];
            char *dl_url = (char *)calloc(1, 4096);
            if (dl_url) {
                codec[0] = '\0';
                json_str(fi, "codec", codec, sizeof(codec));
                json_str(fi, "url", dl_url, 4096);
                if (dl_url[0] && strncmp(dl_url, "https://", 8) == 0) {
                    const wchar_t *ext = L"mp3";
                    int is_flac = 0;
                    if (strstr(codec, "flac") != NULL) { ext = L"flac"; is_flac = 1; }
                    else if (strstr(codec, "aac") != NULL) { ext = L"m4a"; }
                    _snwprintf_s(out_path, out_cap, _TRUNCATE, L"%s\\ym_%s.%s", dest_dir, wid, ext);
                    if (ym_curl_to_file(dl_url, NULL, NULL, out_path) && ym_file_nonempty_w(out_path)) {
                        free(dl_url); free(fi); free(wid);
                        if (out_lossless) *out_lossless = is_flac;
                        return true;
                    }
                    DeleteFileW(out_path);
                }
                free(dl_url);
            }
            free(fi);
        }
    }
    }

    // 2. Fallback: legacy MD5 MP3 320 kbps
    _snwprintf_s(out_path, out_cap, _TRUNCATE, L"%s\\ym_%s.mp3", dest_dir, wid);
    char url[512];
    wchar_t di_w[MAX_PATH];
    _snwprintf_s(di_w, MAX_PATH, _TRUNCATE, L"%s\\ym_di_%s.json", cache_dir, wid);
    snprintf(url, sizeof(url), "https://api.music.yandex.net/tracks/%s/download-info", fetch_id);
    if (!ym_curl_to_file(url, g_ym_token, NULL, di_w)) { free(wid); return false; }
    char *di = ym_read_file_all(di_w, NULL);
    DeleteFileW(di_w);
    if (!di) { free(wid); return false; }

    char *info_url = (char *)calloc(1, 4096);
    char *u = (char *)calloc(1, 4096);
    if (!info_url || !u) { free(info_url); free(u); free(di); free(wid); return false; }
    const char *p = di;
    int best_br = -1;
    while ((p = strstr(p, "\"downloadInfoUrl\"")) != NULL) {
        char br_s[32];
        const char *nx = json_str(p, "downloadInfoUrl", u, 4096);
        if (!nx) break;
        json_num(nx, "bitrateInKbps", br_s, sizeof(br_s));
        int br = atoi(br_s);
        if (u[0] && br > best_br) {
            best_br = br;
            strncpy(info_url, u, 4095);
            info_url[4095] = '\0';
        }
        p = nx;
    }
    free(u); free(di);
    if (!info_url[0]) { free(info_url); free(wid); return false; }

    wchar_t xml_w[MAX_PATH];
    _snwprintf_s(xml_w, MAX_PATH, _TRUNCATE, L"%s\\ym_xml_%s.xml", cache_dir, wid);
    free(wid);
    bool got_xml = ym_curl_to_file(info_url, NULL, NULL, xml_w);
    free(info_url);
    if (!got_xml) return false;
    char *xml = ym_read_file_all(xml_w, NULL);
    DeleteFileW(xml_w);
    if (!xml) return false;

    char host[256], ts_s[64], s[256];
    char *path = (char *)calloc(1, 4096);
    char *sign_in = (char *)calloc(1, 4096);
    char *mp3_url = (char *)calloc(1, 4096);
    bool ok = path && sign_in && mp3_url &&
              xml_tag(xml, "host", host, sizeof(host)) &&
              xml_tag(xml, "path", path, 4096) &&
              xml_tag(xml, "ts", ts_s, sizeof(ts_s)) &&
              xml_tag(xml, "s", s, sizeof(s));
    free(xml);
    if (!ok || !path[0]) { free(path); free(sign_in); free(mp3_url); return false; }

    snprintf(sign_in, 4096, "XGRlBW9FXlekgbPrRHuSiA%s%s", (path[0] == '/') ? path + 1 : path, s);
    char sig[33];
    if (!md5_hex(sign_in, strlen(sign_in), sig)) { free(path); free(sign_in); free(mp3_url); return false; }
    snprintf(mp3_url, 4096, "https://%s/get-mp3/%s/%s%s", host, sig, ts_s, path);
    bool got_mp3 = ym_curl_to_file(mp3_url, NULL, NULL, out_path);
    free(path); free(sign_in); free(mp3_url);
    if (!got_mp3 || !ym_file_nonempty_w(out_path)) { DeleteFileW(out_path); return false; }
    if (out_lossless) *out_lossless = 0;
    return true;
}

static DWORD WINAPI ym_sync_thread(LPVOID param) {
    (void)param;
    ym_load_token();
    wchar_t offline_dir[MAX_PATH], cache_dir[MAX_PATH];
    if (!ym_offline_dir(offline_dir, MAX_PATH) || !ym_cache_dir(cache_dir, MAX_PATH)) {
        bl_push_event_ext(51, 1.0); return 0;
    }
    if (!g_ym_token[0]) { bl_push_event_ext(51, 1.0); return 0; }
    if (!ym_ensure_account(cache_dir)) {
        wchar_t liked_off[MAX_PATH], pls_off[MAX_PATH];
        _snwprintf_s(liked_off, MAX_PATH, _TRUNCATE, L"%s\\ym_liked.tsv", offline_dir);
        _snwprintf_s(pls_off, MAX_PATH, _TRUNCATE, L"%s\\ym_playlists.tsv", offline_dir);
        if (ym_file_nonempty_w(liked_off) || ym_file_nonempty_w(pls_off)) {
            char dir_u8[MAX_PATH * 3];
            WideCharToMultiByte(CP_UTF8, 0, offline_dir, -1, dir_u8, (int)sizeof(dir_u8) - 1, NULL, NULL);
            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : "Офлайн", dir_u8);
            ym_set_buf(g_ym_sync_res, &g_ym_sync_len, sizeof(g_ym_sync_res), res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(51, 0.0);
            return 0;
        }
        bl_push_event_ext(51, 1.0);
        return 0;
    }

    char url[512];
    wchar_t tmp[MAX_PATH];
    wchar_t pl_tsv[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_pls.json", cache_dir);
    _snwprintf_s(pl_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_playlists.tsv", offline_dir);
    snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/list", g_ym_uid);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(pl_tsv, L"wb");
            if (tf) {
                const char *p = js;
                while ((p = strstr(p, "\"kind\"")) != NULL) {
                    char kind[64], title[512], cnt[32], og[512], og_url[600];
                    kind[0] = title[0] = cnt[0] = og[0] = og_url[0] = '\0';
                    json_num(p, "kind", kind, sizeof(kind));
                    const char *nx = json_str(p, "title", title, sizeof(title));
                    if (!nx) break;
                    const char *next_k = strstr(nx, "\"kind\"");
                    const char *obj_end = next_k ? next_k : (nx + strlen(nx));
                    json_num(nx, "trackCount", cnt, sizeof(cnt));
                    const char *ogp = strstr(nx, "\"ogImage\"");
                    if (ogp && ogp < obj_end) {
                        json_str(ogp, "ogImage", og, sizeof(og));
                    } else {
                        const char *cp = strstr(nx, "\"cover\"");
                        if (cp && cp < obj_end) {
                            const char *up = strstr(cp, "\"uri\"");
                            if (up && up < obj_end) json_str(up, "uri", og, sizeof(og));
                        }
                    }
                    format_cover_url(og, og_url, sizeof(og_url));
                    if (kind[0] && title[0]) {
                        fprintf(tf, "%s\t%s\t%s\t%s\n", kind, title, cnt[0] ? cnt : "0", og_url);
                    }
                    p = nx;
                }
                fclose(tf);
            }
            free(js);
        }
    }

    // 2. ALL liked tracks in batches of 100 (no 150-track cap!)
    wchar_t liked_tsv[MAX_PATH];
    _snwprintf_s(liked_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_liked.tsv", offline_dir);
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_likes.json", cache_dir);
    snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks", g_ym_uid);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(liked_tsv, L"wb");
            if (tf) {
                char body[4096];
                int count = 0;
                int blen = snprintf(body, sizeof(body), "track-ids=");
                const char *p = js;
                while ((p = strstr(p, "\"id\"")) != NULL) {
                    char tid[64];
                    p = json_num(p, "id", tid, sizeof(tid));
                    if (!p) break;
                    if (!tid[0]) continue;
                    if (count > 0 && blen < (int)sizeof(body) - 32) body[blen++] = ',';
                    blen += snprintf(body + blen, sizeof(body) - (size_t)blen, "%s", tid);
                    count++;
                    if (count >= 100) {
                        wchar_t ttmp[MAX_PATH];
                        _snwprintf_s(ttmp, MAX_PATH, _TRUNCATE, L"%s\\ym_tr.json", cache_dir);
                        if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                            char *tjs = ym_read_file_all(ttmp, NULL);
                            DeleteFileW(ttmp);
                            if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                        }
                        count = 0;
                        blen = snprintf(body, sizeof(body), "track-ids=");
                    }
                }
                if (count > 0) {
                    wchar_t ttmp[MAX_PATH];
                    _snwprintf_s(ttmp, MAX_PATH, _TRUNCATE, L"%s\\ym_tr.json", cache_dir);
                    if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                        char *tjs = ym_read_file_all(ttmp, NULL);
                        DeleteFileW(ttmp);
                        if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                    }
                }
                fclose(tf);
            }
            free(js);
        }
    }

    // 3. Chart / new releases (cache-busted so it always refreshes)
    wchar_t new_tsv[MAX_PATH];
    _snwprintf_s(new_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_new.tsv", offline_dir);
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_chart.json", cache_dir);
    char chart_url[160];
    snprintf(chart_url, sizeof(chart_url), "https://api.music.yandex.net/landing3/chart?ts=%lld", (long long)time(NULL));
    if (ym_curl_to_file(chart_url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(new_tsv, L"wb");
            if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
            free(js);
        }
    }

    char dir_u8[MAX_PATH * 3];
    WideCharToMultiByte(CP_UTF8, 0, offline_dir, -1, dir_u8, (int)sizeof(dir_u8) - 1, NULL, NULL);
    char res[2048];
    int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : g_ym_uid, dir_u8);
    ym_set_buf(g_ym_sync_res, &g_ym_sync_len, sizeof(g_ym_sync_res), res, (rn > 0) ? (size_t)rn : 0);
    bl_push_event_ext(51, 0.0);
    ym_spawn_playlist_covers(pl_tsv);
    ym_spawn_covers(liked_tsv);
    ym_spawn_covers(new_tsv);
    ym_spawn_offline_covers();
    return 0;
}

typedef struct YmKindJob { char owner[64]; char kind[64]; int add; } YmKindJob;

static DWORD WINAPI ym_playlist_thread(LPVOID param) {
    YmKindJob *j = (YmKindJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH], offline_dir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH) || !ym_offline_dir(offline_dir, MAX_PATH)) {
        free(j); bl_push_event_ext(52, 1.0); return 0;
    }
    wchar_t *wkind = ym_utf8_to_wide(j->kind, strlen(j->kind));
    if (!wkind) { free(j); bl_push_event_ext(52, 1.0); return 0; }
    wchar_t tmp[MAX_PATH], out_tsv[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_pl_%s.json", cache_dir, wkind);
    _snwprintf_s(out_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_pl_%s.tsv", offline_dir, wkind);
    free(wkind);

    if (g_ym_token[0] && ym_ensure_account(cache_dir)) {
        char url[512];
        snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/%s", g_ym_uid, j->kind);
        if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
            char *js = ym_read_file_all(tmp, NULL);
            DeleteFileW(tmp);
            if (js) {
                char ptitle[512];
                json_str(js, "title", ptitle, sizeof(ptitle));
                FILE *tf = _wfopen(out_tsv, L"wb");
                if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                free(js);
                char path_u8[MAX_PATH * 3];
                WideCharToMultiByte(CP_UTF8, 0, out_tsv, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
                char res[2048];
                int rn = snprintf(res, sizeof(res), "%s\n%s\n%s", j->kind, ptitle[0] ? ptitle : "Плейлист", path_u8);
                ym_set_buf(g_ym_pl_res, &g_ym_pl_len, sizeof(g_ym_pl_res), res, (rn > 0) ? (size_t)rn : 0);
                free(j);
                bl_push_event_ext(52, 0.0);
                ym_spawn_covers(out_tsv);
                return 0;
            }
        }
    }
    if (ym_file_nonempty_w(out_tsv)) {
        char path_u8[MAX_PATH * 3];
        WideCharToMultiByte(CP_UTF8, 0, out_tsv, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
        char res[2048];
        int rn = snprintf(res, sizeof(res), "%s\nПлейлист\n%s", j->kind, path_u8);
        ym_set_buf(g_ym_pl_res, &g_ym_pl_len, sizeof(g_ym_pl_res), res, (rn > 0) ? (size_t)rn : 0);
        free(j);
        bl_push_event_ext(52, 0.0);
        ym_spawn_covers(out_tsv);
        return 0;
    }
    free(j);
    bl_push_event_ext(52, 1.0);
    return 0;
}

typedef struct YmTrackJob { char id[64]; int add; int offline; } YmTrackJob;

static DWORD WINAPI ym_fetch_thread(LPVOID param) {
    YmTrackJob *j = (YmTrackJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH], off_dir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH) || !ym_offline_dir(off_dir, MAX_PATH)) {
        free(j); bl_push_event_ext(53, 1.0); return 0;
    }
    wchar_t out_w[MAX_PATH];
    int is_lossless = 0, is_explicit = 0;
    bool ok = false;
    if (!j->offline && ym_find_local_track(j->id, out_w, MAX_PATH, &is_lossless)) {
        ok = true;
    } else if (g_ym_token[0]) {
        ok = ym_download_track_to(j->id, j->offline ? off_dir : cache_dir, cache_dir, out_w, MAX_PATH, &is_lossless, &is_explicit);
    }
    if (!ok) { free(j); bl_push_event_ext(53, 1.0); return 0; }
    if (j->offline) {
        wchar_t *wtid = ym_utf8_to_wide(j->id, strlen(j->id));
        if (wtid) {
            wchar_t off_cov[MAX_PATH], cache_cov[MAX_PATH];
            _snwprintf_s(off_cov, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", off_dir, wtid);
            _snwprintf_s(cache_cov, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", cache_dir, wtid);
            free(wtid);
            if (!ym_valid_image_file_w(off_cov) && ym_valid_image_file_w(cache_cov)) {
                if (CopyFileW(cache_cov, off_cov, FALSE)) {
                    char cov_u8[MAX_PATH * 3];
                    int cl = WideCharToMultiByte(CP_UTF8, 0, off_cov, -1, cov_u8, (int)sizeof(cov_u8) - 1, NULL, NULL);
                    if (cl > 1) {
                        char tmsg[1024];
                        int tn = snprintf(tmsg, sizeof(tmsg), "ym:%s\nfile:%s", j->id, cov_u8);
                        if (tn > 0) bl_push_thumb_ext(tmsg, (size_t)tn);
                    }
                }
            }
        }
    }
    char path_u8[MAX_PATH * 3];
    WideCharToMultiByte(CP_UTF8, 0, out_w, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
    char res[2048];
    int rn = snprintf(res, sizeof(res), "%s\nfile:%s\n%d\n%d", j->id, path_u8, is_lossless, is_explicit);
    ym_push_track(res, (rn > 0) ? (size_t)rn : 0);
    int offline = j->offline;
    free(j);
    bl_push_event_ext(53, offline ? 2.0 : 0.0);
    return 0;
}

static DWORD WINAPI ym_like_thread(LPVOID param) {
    YmTrackJob *j = (YmTrackJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (g_ym_token[0] && ym_cache_dir(cache_dir, MAX_PATH) && ym_ensure_account(cache_dir)) {
        char url[512], body[128];
        wchar_t tmp[MAX_PATH];
        _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_like.tmp", cache_dir);
        snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks/%s",
            g_ym_uid, j->add ? "add-multiple" : "remove");
        snprintf(body, sizeof(body), "track-ids=%s", j->id);
        ym_curl_to_file(url, g_ym_token, body, tmp);
        DeleteFileW(tmp);
    }
    free(j);
    return 0;
}

static DWORD WINAPI ym_like_playlist_thread(LPVOID param) {
    YmKindJob *j = (YmKindJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (g_ym_token[0] && ym_cache_dir(cache_dir, MAX_PATH) && ym_ensure_account(cache_dir)) {
        char url[512], body[192];
        wchar_t tmp[MAX_PATH];
        _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_pllike.tmp", cache_dir);
        snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/playlists/%s",
            g_ym_uid, j->add ? "add-multiple" : "remove");
        snprintf(body, sizeof(body), "values=%s:%s", j->owner, j->kind);
        ym_curl_to_file(url, g_ym_token, body, tmp);
        DeleteFileW(tmp);
    }
    free(j);
    return 0;
}

typedef struct YmSearchJob { char query[512]; } YmSearchJob;

static DWORD WINAPI ym_search_thread(LPVOID param) {
    YmSearchJob *j = (YmSearchJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (!g_ym_token[0] || !ym_cache_dir(cache_dir, MAX_PATH)) {
        free(j); bl_push_event_ext(56, 1.0); return 0;
    }
    char enc[1536], url[2048];
    url_encode_utf8(j->query, enc, sizeof(enc));
    snprintf(url, sizeof(url), "https://api.music.yandex.net/search?type=track&text=%s&page=0", enc);
    wchar_t tmp[MAX_PATH], out_tsv[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_search.json", cache_dir);
    _snwprintf_s(out_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_search.tsv", cache_dir);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(out_tsv, L"wb");
            if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
            free(js);
            char path_u8[MAX_PATH * 3];
            WideCharToMultiByte(CP_UTF8, 0, out_tsv, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\n%s", j->query, path_u8);
            ym_set_buf(g_ym_search_res, &g_ym_search_len, sizeof(g_ym_search_res), res, (rn > 0) ? (size_t)rn : 0);
            free(j);
            bl_push_event_ext(56, 0.0);
            ym_spawn_covers(out_tsv);
            return 0;
        }
    }
    free(j);
    bl_push_event_ext(56, 1.0);
    return 0;
}

int32_t bl_ym_has_token(void) {
    ym_load_token();
    return g_ym_token[0] ? 1 : 0;
}

void bl_ym_set_anticensor(int32_t on) {
    InterlockedExchange(&g_ym_anti_censor, on ? 1 : 0);
}

void bl_ym_set_datasaver(int32_t on) {
    InterlockedExchange(&g_ym_data_saver, on ? 1 : 0);
}

int32_t bl_is_dark(void) {
    DWORD val = 0;
    DWORD sz = sizeof(val);
    LONG r = RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme",
        RRF_RT_REG_DWORD, NULL, &val, &sz);
    if (r != ERROR_SUCCESS) return 1;
    return val == 0 ? 1 : 0;
}

int32_t bl_ym_set_token(const uint8_t *raw, uint64_t n) {
    char tok[512];
    ym_extract_token((const char *)raw, (size_t)n, tok, sizeof(tok));
    if (!tok[0]) return 0;
    wchar_t dir[MAX_PATH];
    if (!ym_appdata_dir(dir, MAX_PATH)) return 0;
    wchar_t path[MAX_PATH];
    _snwprintf_s(path, MAX_PATH, _TRUNCATE, L"%s\\ym_token.dat", dir);
    FILE *f = _wfopen(path, L"wb");
    if (!f) return 0;
    fwrite(tok, 1, strlen(tok), f);
    fclose(f);
    strncpy(g_ym_token, tok, sizeof(g_ym_token) - 1);
    g_ym_token[sizeof(g_ym_token) - 1] = '\0';
    g_ym_loaded = true;
    g_ym_uid[0] = '\0';
    g_ym_user[0] = '\0';
    HANDLE th = CreateThread(NULL, 0, ym_sync_thread, NULL, 0, NULL);
    if (th) CloseHandle(th);
    return 1;
}

void bl_ym_logout(void) {
    g_ym_token[0] = '\0';
    g_ym_uid[0] = '\0';
    g_ym_user[0] = '\0';
    g_ym_loaded = true;
    wchar_t dir[MAX_PATH];
    if (ym_appdata_dir(dir, MAX_PATH)) {
        wchar_t path[MAX_PATH];
        _snwprintf_s(path, MAX_PATH, _TRUNCATE, L"%s\\ym_token.dat", dir);
        DeleteFileW(path);
    }
}

void bl_ym_sync(void) {
    HANDLE th = CreateThread(NULL, 0, ym_sync_thread, NULL, 0, NULL);
    if (th) CloseHandle(th);
    else bl_push_event_ext(51, 1.0);
}

void bl_ym_playlist(const uint8_t *kind, uint64_t n) {
    if (!kind || n == 0) return;
    YmKindJob *j = (YmKindJob *)calloc(1, sizeof(YmKindJob));
    if (!j) return;
    size_t c = (n < sizeof(j->kind) - 1) ? (size_t)n : sizeof(j->kind) - 1;
    memcpy(j->kind, kind, c);
    j->kind[c] = '\0';
    HANDLE th = CreateThread(NULL, 0, ym_playlist_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(52, 1.0); }
}

void bl_ym_fetch(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    YmTrackJob *j = (YmTrackJob *)calloc(1, sizeof(YmTrackJob));
    if (!j) return;
    size_t c = (n < sizeof(j->id) - 1) ? (size_t)n : sizeof(j->id) - 1;
    memcpy(j->id, track_id, c);
    j->id[c] = '\0';
    j->offline = 0;
    HANDLE th = CreateThread(NULL, 0, ym_fetch_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(53, 1.0); }
}

void bl_ym_download_offline(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    YmTrackJob *j = (YmTrackJob *)calloc(1, sizeof(YmTrackJob));
    if (!j) return;
    size_t c = (n < sizeof(j->id) - 1) ? (size_t)n : sizeof(j->id) - 1;
    memcpy(j->id, track_id, c);
    j->id[c] = '\0';
    j->offline = 1;
    HANDLE th = CreateThread(NULL, 0, ym_fetch_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(53, 1.0); }
}

void bl_ym_search(const uint8_t *query, uint64_t n) {
    if (!query || n == 0) return;
    YmSearchJob *j = (YmSearchJob *)calloc(1, sizeof(YmSearchJob));
    if (!j) return;
    size_t c = (n < sizeof(j->query) - 1) ? (size_t)n : sizeof(j->query) - 1;
    memcpy(j->query, query, c);
    j->query[c] = '\0';
    HANDLE th = CreateThread(NULL, 0, ym_search_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(56, 1.0); }
}

void bl_ym_like(const uint8_t *track_id, uint64_t n, int32_t add) {
    if (!track_id || n == 0) return;
    YmTrackJob *j = (YmTrackJob *)calloc(1, sizeof(YmTrackJob));
    if (!j) return;
    size_t c = (n < sizeof(j->id) - 1) ? (size_t)n : sizeof(j->id) - 1;
    memcpy(j->id, track_id, c);
    j->id[c] = '\0';
    j->add = add ? 1 : 0;
    HANDLE th = CreateThread(NULL, 0, ym_like_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else free(j);
}

void bl_ym_like_playlist(const uint8_t *owner, uint64_t on, const uint8_t *kind, uint64_t kn, int32_t add) {
    if (!owner || on == 0 || !kind || kn == 0) return;
    YmKindJob *j = (YmKindJob *)calloc(1, sizeof(YmKindJob));
    if (!j) return;
    size_t co = (on < sizeof(j->owner) - 1) ? (size_t)on : sizeof(j->owner) - 1;
    size_t ck = (kn < sizeof(j->kind) - 1) ? (size_t)kn : sizeof(j->kind) - 1;
    memcpy(j->owner, owner, co); j->owner[co] = '\0';
    memcpy(j->kind, kind, ck); j->kind[ck] = '\0';
    j->add = add ? 1 : 0;
    HANDLE th = CreateThread(NULL, 0, ym_like_playlist_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else free(j);
}

// ---- Cache size & clear

int64_t bl_cache_size(int32_t kind) {
    wchar_t dir[MAX_PATH];
    if (kind == 1) {
        if (!ym_offline_dir(dir, MAX_PATH)) return 0;
        return ym_dir_size_w(dir);
    }
    if (!ym_cache_root(dir, MAX_PATH)) return 0;
    return ym_dir_size_w(dir);
}

void bl_clear_cache(void) {
    wchar_t dir[MAX_PATH];
    if (ym_cache_root(dir, MAX_PATH)) {
        ym_clear_dir_w(dir);
        wchar_t sdir[MAX_PATH];
        ym_cache_dir(sdir, MAX_PATH);
    }
}

void bl_ym_remove_offline(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    wchar_t dir[MAX_PATH];
    if (!ym_offline_dir(dir, MAX_PATH)) return;
    wchar_t *wid = ym_utf8_to_wide((const char *)track_id, (size_t)n);
    if (!wid || !wid[0]) { free(wid); return; }
    const wchar_t *exts[3] = { L"flac", L"m4a", L"mp3" };
    for (int i = 0; i < 3; i++) {
        wchar_t path[MAX_PATH];
        _snwprintf_s(path, MAX_PATH, _TRUNCATE, L"%s\\ym_%s.%s", dir, wid, exts[i]);
        DeleteFileW(path);
    }
    wchar_t cpath[MAX_PATH];
    _snwprintf_s(cpath, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", dir, wid);
    DeleteFileW(cpath);
    free(wid);
}

uint64_t bl_ym_offline_list(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    wchar_t dir[MAX_PATH];
    if (!ym_offline_dir(dir, MAX_PATH)) return 0;
    wchar_t pattern[MAX_PATH];
    _snwprintf_s(pattern, MAX_PATH, _TRUNCATE, L"%s\\ym_*.*", dir);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pattern, &fd);
    if (h == INVALID_HANDLE_VALUE) return 0;
    uint64_t written = 0;
    do {
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
        if (fd.nFileSizeHigh == 0 && fd.nFileSizeLow == 0) continue;
        const wchar_t *name = fd.cFileName;
        if (_wcsnicmp(name, L"ym_", 3) != 0) continue;
        const wchar_t *dot = wcsrchr(name, L'.');
        if (!dot || dot <= name + 3) continue;
        int is_flac = 0;
        if (_wcsicmp(dot, L".flac") == 0) { is_flac = 1; }
        else if (_wcsicmp(dot, L".m4a") != 0 && _wcsicmp(dot, L".mp3") != 0) { continue; }
        size_t id_wlen = (size_t)(dot - (name + 3));
        wchar_t tid_w[128];
        if (id_wlen == 0 || id_wlen >= 127) continue;
        memcpy(tid_w, name + 3, id_wlen * sizeof(wchar_t));
        tid_w[id_wlen] = L'\0';
        wchar_t full_w[MAX_PATH];
        _snwprintf_s(full_w, MAX_PATH, _TRUNCATE, L"%s\\%s", dir, name);
        char tid_u8[256];
        char full_u8[MAX_PATH * 3];
        if (WideCharToMultiByte(CP_UTF8, 0, tid_w, -1, tid_u8, (int)sizeof(tid_u8) - 1, NULL, NULL) <= 1) continue;
        if (WideCharToMultiByte(CP_UTF8, 0, full_w, -1, full_u8, (int)sizeof(full_u8) - 1, NULL, NULL) <= 1) continue;
        char line[MAX_PATH * 3 + 300];
        int ln = snprintf(line, sizeof(line), "%s\tfile:%s\t%d\n", tid_u8, full_u8, is_flac);
        if (ln <= 0) continue;
        if (written + (uint64_t)ln > cap) break;
        memcpy(out + written, line, (size_t)ln);
        written += (uint64_t)ln;
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    if (written > 0) ym_spawn_offline_covers();
    return written;
}

// ---- My Wave

static char g_ym_wave_last[64];
static volatile LONG g_ym_wave_gen = 0;

static DWORD WINAPI ym_wave_thread(LPVOID param) {
    int more = (int)(uintptr_t)param;
    LONG my_gen = more ? g_ym_wave_gen : InterlockedIncrement(&g_ym_wave_gen);
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (!g_ym_token[0] || !ym_cache_dir(cache_dir, MAX_PATH)) {
        bl_push_event_ext(54, 1.0); return 0;
    }
    if (!more) g_ym_wave_last[0] = '\0';
    char url[512];
    if (more && g_ym_wave_last[0]) {
        snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks?queue=%s", g_ym_wave_last);
    } else {
        snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks");
    }
    wchar_t tmp[MAX_PATH], wave_tsv[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_wave.json", cache_dir);
    _snwprintf_s(wave_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_wave.tsv", cache_dir);
    DeleteFileW(tmp);
    if (!more) DeleteFileW(wave_tsv);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        if (g_ym_wave_gen != my_gen) { DeleteFileW(tmp); return 0; }
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(wave_tsv, L"wb");
            if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
            free(js);
            if (g_ym_wave_gen != my_gen) return 0;
            FILE *rf = _wfopen(wave_tsv, L"rb");
            if (rf) {
                char line[2048];
                while (fgets(line, sizeof(line), rf)) {
                    char *tab = strchr(line, '\t');
                    if (tab && tab > line) {
                        size_t n = (size_t)(tab - line);
                        if (n >= sizeof(g_ym_wave_last)) n = sizeof(g_ym_wave_last) - 1;
                        memcpy(g_ym_wave_last, line, n);
                        g_ym_wave_last[n] = '\0';
                    }
                }
                fclose(rf);
            }
            if (ym_file_nonempty_w(wave_tsv)) {
                char path_u8[MAX_PATH * 3];
                int pl = WideCharToMultiByte(CP_UTF8, 0, wave_tsv, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
                if (pl > 1) {
                    ym_set_buf(g_ym_wave_res, &g_ym_wave_len, sizeof(g_ym_wave_res), path_u8, (size_t)(pl - 1));
                    bl_push_event_ext(54, more ? 2.0 : 0.0);
                    ym_spawn_covers(wave_tsv);
                    return 0;
                }
            }
        }
    }
    bl_push_event_ext(54, 1.0);
    return 0;
}

void bl_ym_wave(int32_t more) {
    HANDLE th = CreateThread(NULL, 0, ym_wave_thread, (LPVOID)(uintptr_t)(more ? 1 : 0), 0, NULL);
    if (th) CloseHandle(th);
    else bl_push_event_ext(54, 1.0);
}

// ---- LRCLIB fast lyrics fetcher with early abort and persistent disk cache

static bool json_str_multiline_all(const char *from, const char *key, char *out, size_t cap) {
    out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    size_t pat_len = strlen(pat);
    const char *p = from;
    while ((p = strstr(p, pat)) != NULL) {
        p += pat_len;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p != ':') continue;
        p++;
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
        if (*p != '"') continue;
        p++;
        size_t o = 0;
        bool closed = false;
        while (*p && o < cap - 1) {
            if (*p == '\\' && p[1]) {
                p++;
                if (*p == 'n') out[o++] = '\n';
                else if (*p == 'r') { /* skip */ }
                else if (*p == 't') out[o++] = '\t';
                else out[o++] = *p;
                p++;
            } else if (*p == '"') {
                closed = true;
                break;
            } else {
                out[o++] = *p++;
            }
        }
        if (closed && o > 0) { out[o] = '\0'; return true; }
        out[0] = '\0';
        if (*p) p++;
    }
    return false;
}

static void trim_inplace(char *s) {
    char *start = s;
    while (*start == ' ' || *start == '\t' || *start == '\r' || *start == '\n') start++;
    if (start != s) memmove(s, start, strlen(start) + 1);
    size_t n = strlen(s);
    while (n > 0 && (s[n - 1] == ' ' || s[n - 1] == '\t' || s[n - 1] == '\r' || s[n - 1] == '\n')) s[--n] = '\0';
}

static void strip_title_noise(const char *src, char *out, size_t cap) {
    size_t o = 0;
    int depth_paren = 0, depth_brack = 0;
    for (size_t i = 0; src[i] && o < cap - 1; i++) {
        if (src[i] == ' ' && src[i + 1] == '|' && src[i + 2] == ' ') break;
        if (src[i] == '(') { depth_paren++; continue; }
        if (src[i] == ')' && depth_paren > 0) { depth_paren--; continue; }
        if (src[i] == '[') { depth_brack++; continue; }
        if (src[i] == ']' && depth_brack > 0) { depth_brack--; continue; }
        if (depth_paren > 0 || depth_brack > 0) continue;
        if (src[i] == ' ' && o > 0 && out[o - 1] == ' ') continue;
        out[o++] = src[i];
    }
    out[o] = '\0';
    trim_inplace(out);
}

static void primary_artist_of(const char *artist, char *out, size_t cap) {
    strncpy(out, artist, cap - 1);
    out[cap - 1] = '\0';
    char *cut = NULL, *p;
    if ((p = strchr(out, ',')) != NULL && (!cut || p < cut)) cut = p;
    if ((p = strchr(out, ';')) != NULL && (!cut || p < cut)) cut = p;
    for (p = out; *p; p++) {
        if (_strnicmp(p, " feat.", 6) == 0 || _strnicmp(p, " feat ", 6) == 0 ||
            _strnicmp(p, " ft.", 4) == 0 || _strnicmp(p, " ft ", 4) == 0 ||
            _strnicmp(p, " x ", 3) == 0) {
            if (!cut || p < cut) cut = p;
            break;
        }
    }
    if (cut) *cut = '\0';
    trim_inplace(out);
}

static void split_artist_title(char *artist, size_t acap, char *title) {
    const char *seps[3] = { " \xE2\x80\x94 ", " \xE2\x80\x93 ", " - " };
    for (int i = 0; i < 3; i++) {
        char *sep = strstr(title, seps[i]);
        if (sep && sep > title) {
            size_t alen = (size_t)(sep - title);
            if (alen >= acap) alen = acap - 1;
            memcpy(artist, title, alen);
            artist[alen] = '\0';
            trim_inplace(artist);
            const char *rest = sep + strlen(seps[i]);
            memmove(title, rest, strlen(rest) + 1);
            trim_inplace(title);
            return;
        }
    }
}

static bool lrc_curl_fast(const char *url, const wchar_t *tmp_path, char *out_lyr, size_t cap) {
    wchar_t sysdir[MAX_PATH];
    DWORD sn = GetSystemDirectoryW(sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(sysdir, MAX_PATH, L"C:\\Windows\\System32");
    wchar_t *wurl = ym_utf8_to_wide(url, strlen(url));
    if (!wurl) return false;
    DeleteFileW(tmp_path);
    wchar_t cmd[4096];
    _snwprintf_s(cmd, 4096, _TRUNCATE,
        L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke -H \"User-Agent: bloodPlayer/1.0\" --connect-timeout 5 --max-time 12 -o \"%s\" \"%s\"",
        sysdir, tmp_path, wurl);
    free(wurl);

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        return false;
    }

    bool found = false;
    DWORD t0 = GetTickCount();
    DWORD exit_code = 1;
    for (;;) {
        DWORD wait = WaitForSingleObject(pi.hProcess, 100);
        char *buf = ym_read_file_all(tmp_path, NULL);
        if (buf) {
            if (json_str_multiline_all(buf, "syncedLyrics", out_lyr, cap)) {
                free(buf); found = true;
                if (wait == WAIT_TIMEOUT) TerminateProcess(pi.hProcess, 0);
                break;
            }
            if ((GetTickCount() - t0) >= 1200 && json_str_multiline_all(buf, "plainLyrics", out_lyr, cap)) {
                free(buf); found = true;
                if (wait == WAIT_TIMEOUT) TerminateProcess(pi.hProcess, 0);
                break;
            }
            free(buf);
        }
        if (wait != WAIT_TIMEOUT) { GetExitCodeProcess(pi.hProcess, &exit_code); break; }
    }
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    if (!found && (exit_code == 0 || exit_code == 18 || exit_code == 28)) {
        char *buf = ym_read_file_all(tmp_path, NULL);
        if (buf) {
            if (json_str_multiline_all(buf, "syncedLyrics", out_lyr, cap) ||
                json_str_multiline_all(buf, "plainLyrics", out_lyr, cap)) {
                found = true;
            }
            free(buf);
        }
    }
    DeleteFileW(tmp_path);
    return found;
}

typedef struct LyricsJob { char artist[256]; char title[256]; } LyricsJob;

static DWORD WINAPI lyrics_thread(LPVOID param) {
    LyricsJob *j = (LyricsJob *)param;
    wchar_t cache_dir[MAX_PATH], lrc_dir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH) || !ym_lyrics_cache_dir(lrc_dir, MAX_PATH) || !j->title[0]) {
        free(j); bl_push_event_ext(55, 1.0); return 0;
    }

    char clean_artist[256], clean_title[256], prim_artist[256];
    strip_title_noise(j->artist, clean_artist, sizeof(clean_artist));
    strip_title_noise(j->title, clean_title, sizeof(clean_title));
    split_artist_title(clean_artist, sizeof(clean_artist), clean_title);
    primary_artist_of(clean_artist, prim_artist, sizeof(prim_artist));

    char cache_key[520];
    snprintf(cache_key, sizeof(cache_key), "%s|%s", clean_artist, clean_title);
    uint64_t h = fnv1a_64(cache_key);
    wchar_t cached_lrc[MAX_PATH];
    _snwprintf_s(cached_lrc, MAX_PATH, _TRUNCATE, L"%s\\%016llx.lrc", lrc_dir, (unsigned long long)h);
    if (ym_file_nonempty_w(cached_lrc)) {
        char p_u8[MAX_PATH * 3];
        int pl = WideCharToMultiByte(CP_UTF8, 0, cached_lrc, -1, p_u8, (int)sizeof(p_u8) - 1, NULL, NULL);
        if (pl > 1) {
            ym_set_buf(g_ym_lrc_res, &g_ym_lrc_len, sizeof(g_ym_lrc_res), p_u8, (size_t)(pl - 1));
            free(j);
            bl_push_event_ext(55, 0.0);
            return 0;
        }
    }

    char ea[768], ep[768], et[768];
    url_encode_utf8(clean_artist, ea, sizeof(ea));
    url_encode_utf8(prim_artist, ep, sizeof(ep));
    url_encode_utf8(clean_title, et, sizeof(et));

    wchar_t tmp[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\lyrics.json", cache_dir);

    char *lyr = (char *)calloc(1, 65536);
    if (!lyr) { free(j); bl_push_event_ext(55, 1.0); return 0; }

    char urls[5][2048];
    int nurls = 0;
    if (ea[0] && et[0]) {
        snprintf(urls[nurls++], 2048, "https://lrclib.net/api/get?artist_name=%s&track_name=%s", ea, et);
        snprintf(urls[nurls++], 2048, "https://lrclib.net/api/search?artist_name=%s&track_name=%s", ea, et);
    }
    if (ep[0] && et[0] && strcmp(ep, ea) != 0) {
        snprintf(urls[nurls++], 2048, "https://lrclib.net/api/get?artist_name=%s&track_name=%s", ep, et);
    }
    if (ep[0] && et[0]) {
        snprintf(urls[nurls++], 2048, "https://lrclib.net/api/search?q=%s%%20%s", ep, et);
    }
    if (et[0]) {
        snprintf(urls[nurls++], 2048, "https://lrclib.net/api/search?q=%s", et);
    }

    bool ok = false;
    for (int i = 0; i < nurls; i++) {
        if (lrc_curl_fast(urls[i], tmp, lyr, 65536)) { ok = true; break; }
    }
    if (ok && lyr[0]) {
        FILE *f = _wfopen(cached_lrc, L"wb");
        if (f) { fwrite(lyr, 1, strlen(lyr), f); fclose(f); }
        char p_u8[MAX_PATH * 3];
        int pl = WideCharToMultiByte(CP_UTF8, 0, cached_lrc, -1, p_u8, (int)sizeof(p_u8) - 1, NULL, NULL);
        if (pl > 1) {
            ym_set_buf(g_ym_lrc_res, &g_ym_lrc_len, sizeof(g_ym_lrc_res), p_u8, (size_t)(pl - 1));
            free(lyr); free(j);
            bl_push_event_ext(55, 0.0);
            return 0;
        }
    }
    free(lyr); free(j);
    bl_push_event_ext(55, 1.0);
    return 0;
}

void bl_fetch_lyrics(const uint8_t *artist, uint64_t an, const uint8_t *title, uint64_t tn) {
    if (!title || tn == 0) return;
    LyricsJob *j = (LyricsJob *)calloc(1, sizeof(LyricsJob));
    if (!j) return;
    if (artist && an > 0) {
        size_t ca = (an < sizeof(j->artist) - 1) ? (size_t)an : sizeof(j->artist) - 1;
        memcpy(j->artist, artist, ca); j->artist[ca] = '\0';
    }
    size_t ct = (tn < sizeof(j->title) - 1) ? (size_t)tn : sizeof(j->title) - 1;
    memcpy(j->title, title, ct); j->title[ct] = '\0';
    HANDLE th = CreateThread(NULL, 0, lyrics_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(55, 1.0); }
}

// ---- Auto-Updater via GitHub Releases API

static int semver_cmp(const char *a, const char *b) {
    if (*a == 'v' || *a == 'V') a++;
    if (*b == 'v' || *b == 'V') b++;
    int a1 = 0, a2 = 0, a3 = 0;
    int b1 = 0, b2 = 0, b3 = 0;
    sscanf(a, "%d.%d.%d", &a1, &a2, &a3);
    sscanf(b, "%d.%d.%d", &b1, &b2, &b3);
    if (a1 != b1) return a1 - b1;
    if (a2 != b2) return a2 - b2;
    return a3 - b3;
}

static DWORD WINAPI update_check_thread(LPVOID param) {
    int manual = (int)(uintptr_t)param;
    wchar_t cache_dir[MAX_PATH], tmp[MAX_PATH], sysdir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH)) {
        if (manual) bl_push_event_ext(57, -1.0);
        return 0;
    }
    DWORD sn = GetSystemDirectoryW(sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(sysdir, MAX_PATH, L"C:\\Windows\\System32");
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\gh_release.json", cache_dir);
    DeleteFileW(tmp);

    wchar_t cmd[2048];
    _snwprintf_s(cmd, 2048, _TRUNCATE,
        L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 6 --max-time 10 "
        L"-H \"Accept: application/vnd.github+json\" -H \"User-Agent: bloodPlayer/%hs\" "
        L"-o \"%s\" \"https://api.github.com/repos/%hs/releases/latest\"",
        sysdir, BLOOD_APP_VERSION, tmp, BLOOD_UPDATE_REPO);
    if (ym_run_hidden(cmd) != 0) {
        DeleteFileW(tmp);
        if (manual) bl_push_event_ext(57, -1.0);
        return 0;
    }
    char *js = ym_read_file_all(tmp, NULL);
    DeleteFileW(tmp);
    if (!js) { if (manual) bl_push_event_ext(57, -1.0); return 0; }

    char tag[64];
    json_str(js, "tag_name", tag, sizeof(tag));
    if (!tag[0]) { free(js); if (manual) bl_push_event_ext(57, -1.0); return 0; }
    if (semver_cmp(tag, BLOOD_APP_VERSION) <= 0) {
        free(js);
        if (manual) bl_push_event_ext(57, 0.0);
        return 0;
    }

    char dl_url[2048];
    dl_url[0] = '\0';
    const char *p = strstr(js, "\"assets\"");
    if (p) {
        while ((p = strstr(p, "\"browser_download_url\"")) != NULL) {
            char cand[2048];
            const char *nx = json_str(p, "browser_download_url", cand, sizeof(cand));
            if (!nx) break;
            size_t cl = strlen(cand);
            if (cl > 4 && _stricmp(cand + cl - 4, ".exe") == 0) {
                strncpy(dl_url, cand, sizeof(dl_url) - 1);
                break;
            }
            if (cl > 4 && _stricmp(cand + cl - 4, ".zip") == 0 && strstr(cand, "win") != NULL && !dl_url[0]) {
                strncpy(dl_url, cand, sizeof(dl_url) - 1);
            }
            p = nx;
        }
    }
    if (!dl_url[0]) json_str(js, "html_url", dl_url, sizeof(dl_url));
    free(js);

    const char *ver_clean = (tag[0] == 'v' || tag[0] == 'V') ? tag + 1 : tag;
    char res[4096];
    int rn = snprintf(res, sizeof(res), "%s\t%s", ver_clean, dl_url);
    ym_set_buf(g_ym_upd_res, &g_ym_upd_len, sizeof(g_ym_upd_res), res, (rn > 0) ? (size_t)rn : 0);
    bl_push_event_ext(57, 1.0);
    return 0;
}

void bl_update_check(int32_t manual) {
    HANDLE th = CreateThread(NULL, 0, update_check_thread, (LPVOID)(uintptr_t)(manual ? 1 : 0), 0, NULL);
    if (th) CloseHandle(th);
    else if (manual) bl_push_event_ext(57, -1.0);
}

typedef struct UpdJob { char url[2048]; } UpdJob;

static DWORD WINAPI update_install_thread(LPVOID param) {
    UpdJob *j = (UpdJob *)param;
    size_t ul = strlen(j->url);
    bool is_exe = (ul > 4 && _stricmp(j->url + ul - 4, ".exe") == 0);
    bool is_zip = (ul > 4 && _stricmp(j->url + ul - 4, ".zip") == 0);
    if (!is_exe && !is_zip) {
        wchar_t *wurl = ym_utf8_to_wide(j->url, ul);
        if (wurl) { ShellExecuteW(NULL, L"open", wurl, NULL, NULL, SW_SHOWNORMAL); free(wurl); }
        free(j);
        return 0;
    }

    wchar_t tmp_dir[MAX_PATH], dst[MAX_PATH], cur_exe[MAX_PATH], bat[MAX_PATH];
    if (!GetTempPathW(MAX_PATH - 64, tmp_dir) || !GetModuleFileNameW(NULL, cur_exe, MAX_PATH)) {
        free(j); bl_push_event_ext(57, -1.0); return 0;
    }
    _snwprintf_s(dst, MAX_PATH, _TRUNCATE, L"%sbloodPlayer_update.%s", tmp_dir, is_zip ? L"zip" : L"exe");
    DeleteFileW(dst);
    if (!ym_curl_to_file(j->url, NULL, NULL, dst) || !ym_file_nonempty_w(dst)) {
        free(j); bl_push_event_ext(57, -1.0); return 0;
    }
    free(j);

    _snwprintf_s(bat, MAX_PATH, _TRUNCATE, L"%sbloodPlayer_updater.bat", tmp_dir);
    char dst_u8[MAX_PATH * 3], exe_u8[MAX_PATH * 3], stage_u8[MAX_PATH * 3];
    wchar_t stage_w[MAX_PATH];
    _snwprintf_s(stage_w, MAX_PATH, _TRUNCATE, L"%sbloodPlayer_upd_stage", tmp_dir);
    WideCharToMultiByte(CP_ACP, 0, dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
    WideCharToMultiByte(CP_ACP, 0, cur_exe, -1, exe_u8, (int)sizeof(exe_u8) - 1, NULL, NULL);
    WideCharToMultiByte(CP_ACP, 0, stage_w, -1, stage_u8, (int)sizeof(stage_u8) - 1, NULL, NULL);

    FILE *f = _wfopen(bat, L"wb");
    if (!f) { bl_push_event_ext(57, -1.0); return 0; }
    if (is_zip) {
        fprintf(f,
            "@echo off\r\n"
            "timeout /t 2 /nobreak >nul\r\n"
            "rmdir /s /q \"%s\" 2>nul\r\n"
            "mkdir \"%s\"\r\n"
            "tar.exe -xf \"%s\" -C \"%s\"\r\n"
            "for /r \"%s\" %%%%F in (bloodPlayer.exe) do (\r\n"
            "  move /y \"%%%%F\" \"%s\"\r\n"
            "  goto :run\r\n"
            ")\r\n"
            ":run\r\n"
            "rmdir /s /q \"%s\" 2>nul\r\n"
            "del /q \"%s\" 2>nul\r\n"
            "start \"\" \"%s\"\r\n"
            "del \"%%~f0\"\r\n",
            stage_u8, stage_u8, dst_u8, stage_u8, stage_u8, exe_u8, stage_u8, dst_u8, exe_u8);
    } else {
        fprintf(f,
            "@echo off\r\n"
            "timeout /t 2 /nobreak >nul\r\n"
            "move /y \"%s\" \"%s\"\r\n"
            "start \"\" \"%s\"\r\n"
            "del \"%%~f0\"\r\n",
            dst_u8, exe_u8, exe_u8);
    }
    fclose(f);

    wchar_t cmd[MAX_PATH * 2];
    _snwprintf_s(cmd, MAX_PATH * 2, _TRUNCATE, L"cmd.exe /c \"%s\"", bat);
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    if (CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW | DETACHED_PROCESS, NULL, NULL, &si, &pi)) {
        CloseHandle(pi.hProcess);
        CloseHandle(pi.hThread);
        ExitProcess(0);
    }
    bl_push_event_ext(57, -1.0);
    return 0;
}

void bl_update_install(const uint8_t *url, uint64_t n) {
    if (!url || n == 0) return;
    UpdJob *j = (UpdJob *)calloc(1, sizeof(UpdJob));
    if (!j) return;
    size_t c = (n < sizeof(j->url) - 1) ? (size_t)n : sizeof(j->url) - 1;
    memcpy(j->url, url, c);
    j->url[c] = '\0';
    HANDLE th = CreateThread(NULL, 0, update_install_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(57, -1.0); }
}

static bool ym_download_and_push_cover(const wchar_t *cache_dir, const char *key, const char *fname, const char *url, char *out_file_uri, size_t cap) {
    if (out_file_uri && cap > 0) out_file_uri[0] = '\0';
    if (!key[0] || !fname[0] || strncmp(url, "https://", 8) != 0) return false;
    wchar_t *wf = ym_utf8_to_wide(fname, strlen(fname));
    if (!wf) return false;
    wchar_t dst[MAX_PATH];
    _snwprintf_s(dst, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, wf);
    free(wf);
    bool ok = ym_file_nonempty_w(dst);
    if (!ok) ok = ym_curl_to_file(url, NULL, NULL, dst);
    if (!ok) return false;
    char dst_u8[MAX_PATH * 3];
    int dl = WideCharToMultiByte(CP_UTF8, 0, dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
    if (dl > 1) {
        if (out_file_uri && cap > 0) snprintf(out_file_uri, cap, "file:%s", dst_u8);
        char msg[1024];
        int mn = snprintf(msg, sizeof(msg), "%s\nfile:%s", key, dst_u8);
        if (mn > 0) bl_push_thumb_ext(msg, (size_t)mn);
        return true;
    }
    return false;
}

typedef struct YmStrJob { char val[1024]; } YmStrJob;

static DWORD WINAPI ym_artist_thread(LPVOID param) {
    YmStrJob *j = (YmStrJob *)param;
    char uri_str[1024];
    strncpy(uri_str, j->val, sizeof(uri_str) - 1);
    uri_str[sizeof(uri_str) - 1] = '\0';
    free(j);
    ym_load_token();
    if (!g_ym_token[0] || strncmp(uri_str, "ym:artist:", 10) != 0) { bl_push_event_ext(58, 1.0); return 0; }
    wchar_t cache_dir[MAX_PATH];
    ym_cache_dir(cache_dir, MAX_PATH);
    const char *tail = uri_str + 10;
    char artist_id[64] = {0};
    char artist_name[512] = {0};
    const char *colon = strchr(tail, ':');
    if (colon) {
        size_t idl = (size_t)(colon - tail);
        bool all_digits = idl > 0 && idl < sizeof(artist_id);
        for (size_t i = 0; i < idl && all_digits; i++) {
            if (tail[i] < '0' || tail[i] > '9') all_digits = false;
        }
        if (all_digits) {
            memcpy(artist_id, tail, idl);
            artist_id[idl] = '\0';
            strncpy(artist_name, colon + 1, sizeof(artist_name) - 1);
        } else {
            strncpy(artist_name, tail, sizeof(artist_name) - 1);
        }
    } else {
        strncpy(artist_name, tail, sizeof(artist_name) - 1);
    }
    if (!artist_id[0] && artist_name[0]) {
        char enc[1024], surl[1536];
        url_encode_utf8(artist_name, enc, sizeof(enc));
        snprintf(surl, sizeof(surl), "https://api.music.yandex.net/search?type=artist&text=%s&page=0", enc);
        wchar_t stmp[MAX_PATH];
        _snwprintf_s(stmp, MAX_PATH, _TRUNCATE, L"%s\\ym_ar_search.json", cache_dir);
        if (ym_curl_to_file(surl, g_ym_token, NULL, stmp)) {
            char *sjs = ym_read_file_all(stmp, NULL);
            DeleteFileW(stmp);
            if (sjs) {
                const char *arr = strstr(sjs, "\"artists\"");
                const char *res = arr ? strstr(arr, "\"results\"") : NULL;
                if (res) json_num(res, "id", artist_id, sizeof(artist_id));
                free(sjs);
            }
        }
    }
    if (!artist_id[0]) { bl_push_event_ext(58, 1.0); return 0; }
    wchar_t *waid = ym_utf8_to_wide(artist_id, strlen(artist_id));
    if (!waid) { bl_push_event_ext(58, 1.0); return 0; }
    char url[512];
    snprintf(url, sizeof(url), "https://api.music.yandex.net/artists/%s/brief-info", artist_id);
    wchar_t tmp[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_ar_%s.json", cache_dir, waid);
    if (!ym_curl_to_file(url, g_ym_token, NULL, tmp)) { free(waid); bl_push_event_ext(58, 1.0); return 0; }
    char *js = ym_read_file_all(tmp, NULL);
    DeleteFileW(tmp);
    if (!js) { free(waid); bl_push_event_ext(58, 1.0); return 0; }

    char aname[256] = {0}, acov[512] = {0}, acurl[600] = {0}, ogcov[512] = {0}, ogurl[600] = {0}, adesc[1024] = {0}, listeners[64] = {0}, av_uri[1024] = {0}, bg_uri[1024] = {0};
    const char *js_end = js + strlen(js);
    const char *res_k = strstr(js, "\"result\"");
    const char *res_brace = res_k ? strchr(res_k, '{') : js;
    const char *res_end = res_brace ? find_obj_end(res_brace, js_end) : js_end;
    const char *ar_obj = find_top_key(res_brace, res_end, "artist");
    const char *pop_sec = find_top_key(res_brace, res_end, "popularTracks");
    const char *alb_sec = find_top_key(res_brace, res_end, "albums");
    const char *also_sec = find_top_key(res_brace, res_end, "alsoAlbums");
    const char *stats_sec = find_top_key(res_brace, res_end, "stats");
    if (ar_obj && *ar_obj == '{') {
        const char *ar_end = find_obj_end(ar_obj, res_end);
        json_str(ar_obj, "name", aname, sizeof(aname));
        const char *cp = strstr(ar_obj, "\"cover\"");
        if (cp && cp < ar_end) {
            const char *up = strstr(cp, "\"uri\"");
            if (up && up < ar_end) json_str(up, "uri", acov, sizeof(acov));
        }
        const char *ogp = strstr(ar_obj, "\"ogImage\"");
        if (ogp && ogp < ar_end) json_str(ogp, "ogImage", ogcov, sizeof(ogcov));
        const char *dp = find_top_key(ar_obj, ar_end, "description");
        if (dp) {
            if (*dp == '{') {
                const char *dend = find_obj_end(dp, ar_end);
                const char *tp = find_top_key(dp, dend, "text");
                if (tp) json_str(dp, "text", adesc, sizeof(adesc));
            } else if (*dp == '"') {
                json_str(ar_obj, "description", adesc, sizeof(adesc));
            }
        }
    }
    if (stats_sec && *stats_sec == '{') {
        const char *st_end = find_obj_end(stats_sec, res_end);
        const char *lm = find_top_key(stats_sec, st_end, "lastMonthListeners");
        if (lm) json_num(stats_sec, "lastMonthListeners", listeners, sizeof(listeners));
    }
    for (char *q = adesc; *q; q++) {
        if (*q == '\r' || *q == '\n' || *q == '\t') *q = ' ';
    }
    if (!adesc[0] && listeners[0] && strcmp(listeners, "0") != 0) {
        snprintf(adesc, sizeof(adesc), "Слушателей за месяц: %s", listeners);
    }
    format_cover_url_size(acov, "600x600", acurl, sizeof(acurl));
    format_cover_url_size(ogcov[0] ? ogcov : acov, "1000x1000", ogurl, sizeof(ogurl));
    if (acurl[0]) {
        char av_fname[96];
        snprintf(av_fname, sizeof(av_fname), "ym_ar_p_%s.jpg", artist_id);
        ym_download_and_push_cover(cache_dir, uri_str, av_fname, acurl, av_uri, sizeof(av_uri));
    }
    if (ogurl[0]) {
        char bg_fname[96];
        snprintf(bg_fname, sizeof(bg_fname), "ym_ar_bg_%s.jpg", artist_id);
        ym_download_and_push_cover(cache_dir, "", bg_fname, ogurl, bg_uri, sizeof(bg_uri));
    }

    wchar_t tr_tsv[MAX_PATH], al_tsv[MAX_PATH];
    _snwprintf_s(tr_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_ar_%s_tracks.tsv", cache_dir, waid);
    _snwprintf_s(al_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_ar_%s_albums.tsv", cache_dir, waid);
    free(waid);

    FILE *tf = _wfopen(tr_tsv, L"wb");
    if (tf) {
        if (pop_sec && *pop_sec == '[') {
            int depth = 0; bool in_s = false, esc = false;
            const char *pe = res_end;
            for (const char *q = pop_sec; q < res_end; q++) {
                if (in_s) { if (esc) esc = false; else if (*q == '\\') esc = true; else if (*q == '"') in_s = false; }
                else if (*q == '"') in_s = true;
                else if (*q == '[') depth++;
                else if (*q == ']') { depth--; if (depth == 0) { pe = q + 1; break; } }
            }
            size_t plen = (size_t)(pe - pop_sec);
            char *slice = (char *)malloc(plen + 1);
            if (slice) { memcpy(slice, pop_sec, plen); slice[plen] = '\0'; write_tracks_tsv(slice, tf); free(slice); }
        }
        fclose(tf);
    }

    FILE *af = _wfopen(al_tsv, L"wb");
    if (af) {
        char seen_al[36][64];
        int al_cnt = 0;
        const char *sections[2] = { alb_sec, also_sec };
        for (int si = 0; si < 2; si++) {
            const char *sec = sections[si];
            if (!sec || *sec != '[') continue;
            const char *p = sec + 1;
            while (al_cnt < 36 && p < res_end) {
                while (p < res_end && (*p == ' ' || *p == '\n' || *p == '\r' || *p == '\t' || *p == ',')) p++;
                if (p >= res_end || *p == ']') break;
                if (*p != '{') { p++; continue; }
                const char *obj_end = find_obj_end(p, res_end);
                char aid[64] = {0}, atitle[512] = {0}, ayear[32] = {0}, alcov[512] = {0}, alurl[600] = {0}, al_local[1024] = {0};
                json_num(p, "id", aid, sizeof(aid));
                const char *tp = find_top_key(p, obj_end, "title");
                if (tp) json_str(p, "title", atitle, sizeof(atitle));
                const char *yp = find_top_key(p, obj_end, "year");
                if (yp) json_num(p, "year", ayear, sizeof(ayear));
                const char *cp = find_top_key(p, obj_end, "coverUri");
                if (cp) json_str(p, "coverUri", alcov, sizeof(alcov));
                if (!alcov[0]) {
                    const char *ogp = find_top_key(p, obj_end, "ogImage");
                    if (ogp) json_str(p, "ogImage", alcov, sizeof(alcov));
                }
                format_cover_url(alcov, alurl, sizeof(alurl));
                if (aid[0] && atitle[0]) {
                    bool dup = false;
                    for (int k = 0; k < al_cnt; k++) {
                        if (strcmp(seen_al[k], aid) == 0) { dup = true; break; }
                    }
                    if (!dup) {
                        strncpy(seen_al[al_cnt], aid, sizeof(seen_al[0]) - 1);
                        seen_al[al_cnt][sizeof(seen_al[0]) - 1] = '\0';
                        if (alurl[0]) {
                            char ak[96], afn[96];
                            snprintf(ak, sizeof(ak), "ym:album:%s", aid);
                            snprintf(afn, sizeof(afn), "ym_al_%s.jpg", aid);
                            ym_download_and_push_cover(cache_dir, ak, afn, alurl, al_local, sizeof(al_local));
                        }
                        fprintf(af, "%s\t%s\t%s\t%s\t%s\n", aid, atitle, ayear, alurl, al_local);
                        al_cnt++;
                    }
                }
                p = obj_end;
            }
        }
        fclose(af);
    }
    free(js);

    char tr_u8[MAX_PATH * 3], al_u8[MAX_PATH * 3], res[4096];
    WideCharToMultiByte(CP_UTF8, 0, tr_tsv, -1, tr_u8, (int)sizeof(tr_u8) - 1, NULL, NULL);
    WideCharToMultiByte(CP_UTF8, 0, al_tsv, -1, al_u8, (int)sizeof(al_u8) - 1, NULL, NULL);
    int rn = snprintf(res, sizeof(res), "%s\n%s\n%s\n%s\n%s\n%s\n%s", uri_str, aname[0] ? aname : artist_name, av_uri, bg_uri, adesc, tr_u8, al_u8);
    ym_set_buf(g_ym_artist_res, &g_ym_artist_len, sizeof(g_ym_artist_res), res, (rn > 0) ? (size_t)rn : 0);
    bl_push_event_ext(58, 0.0);
    ym_spawn_covers(tr_tsv);
    return 0;
}

void bl_ym_artist(const uint8_t *uri_raw, uint64_t n) {
    if (!uri_raw || n == 0) return;
    YmStrJob *j = (YmStrJob *)calloc(1, sizeof(YmStrJob));
    if (!j) return;
    size_t c = (n < sizeof(j->val) - 1) ? (size_t)n : sizeof(j->val) - 1;
    memcpy(j->val, uri_raw, c);
    j->val[c] = '\0';
    HANDLE th = CreateThread(NULL, 0, ym_artist_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(58, 1.0); }
}

static DWORD WINAPI ym_album_thread(LPVOID param) {
    YmStrJob *j = (YmStrJob *)param;
    char album_id[128];
    strncpy(album_id, j->val, sizeof(album_id) - 1);
    album_id[sizeof(album_id) - 1] = '\0';
    free(j);
    ym_load_token();
    if (!g_ym_token[0] || !album_id[0]) { bl_push_event_ext(59, 1.0); return 0; }
    wchar_t cache_dir[MAX_PATH];
    ym_cache_dir(cache_dir, MAX_PATH);
    wchar_t *waid = ym_utf8_to_wide(album_id, strlen(album_id));
    if (!waid) { bl_push_event_ext(59, 1.0); return 0; }
    char url[512];
    snprintf(url, sizeof(url), "https://api.music.yandex.net/albums/%s/with-tracks", album_id);
    wchar_t tmp[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_al_%s.json", cache_dir, waid);
    if (!ym_curl_to_file(url, g_ym_token, NULL, tmp)) { free(waid); bl_push_event_ext(59, 1.0); return 0; }
    char *js = ym_read_file_all(tmp, NULL);
    DeleteFileW(tmp);
    if (!js) { free(waid); bl_push_event_ext(59, 1.0); return 0; }

    char title[512] = {0}, artist[256] = {0}, year[32] = {0}, cov[512] = {0}, curl[600] = {0}, cov_uri[1024] = {0};
    const char *vol = strstr(js, "\"volumes\"");
    const char *head_end = vol ? vol : (js + strlen(js));
    const char *tp = strstr(js, "\"title\"");
    if (tp && tp < head_end) json_str(tp, "title", title, sizeof(title));
    const char *yp = strstr(js, "\"year\"");
    if (yp && yp < head_end) json_num(yp, "year", year, sizeof(year));
    const char *ar = strstr(js, "\"artists\"");
    if (ar && ar < head_end) json_str(ar, "name", artist, sizeof(artist));
    const char *cp = strstr(js, "\"coverUri\"");
    if (cp && cp < head_end) json_str(cp, "coverUri", cov, sizeof(cov));
    format_cover_url(cov, curl, sizeof(curl));
    if (curl[0]) {
        char ak[96], afn[96];
        snprintf(ak, sizeof(ak), "ym:album:%s", album_id);
        snprintf(afn, sizeof(afn), "ym_al_%s.jpg", album_id);
        ym_download_and_push_cover(cache_dir, ak, afn, curl, cov_uri, sizeof(cov_uri));
    }

    wchar_t tr_tsv[MAX_PATH];
    _snwprintf_s(tr_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_al_%s_tracks.tsv", cache_dir, waid);
    free(waid);
    FILE *tf = _wfopen(tr_tsv, L"wb");
    if (tf) { write_tracks_tsv(vol ? vol : js, tf); fclose(tf); }
    free(js);

    char tr_u8[MAX_PATH * 3], res[4096];
    WideCharToMultiByte(CP_UTF8, 0, tr_tsv, -1, tr_u8, (int)sizeof(tr_u8) - 1, NULL, NULL);
    int rn = snprintf(res, sizeof(res), "%s\n%s\n%s\n%s\n%s\n%s", album_id, title, artist, year, cov_uri, tr_u8);
    ym_push_album(res, (rn > 0) ? (size_t)rn : 0);
    bl_push_event_ext(59, 0.0);
    ym_spawn_covers(tr_tsv);
    return 0;
}

void bl_ym_album(const uint8_t *album_id_raw, uint64_t n) {
    if (!album_id_raw || n == 0) return;
    YmStrJob *j = (YmStrJob *)calloc(1, sizeof(YmStrJob));
    if (!j) return;
    size_t c = (n < sizeof(j->val) - 1) ? (size_t)n : sizeof(j->val) - 1;
    memcpy(j->val, album_id_raw, c);
    j->val[c] = '\0';
    HANDLE th = CreateThread(NULL, 0, ym_album_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(59, 1.0); }
}
