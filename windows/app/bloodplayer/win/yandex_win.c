// Optional Yandex Music API client for Windows 11.
// Uses built-in curl.exe (--ssl-no-revoke) and Win32 CryptoAPI (MD5) — zero external dependencies.
// OAuth token is stored only in %APPDATA%\bloodPlayer\ym_token.dat (never in state.json or logs).
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <wincrypt.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern void bl_push_event_ext(int32_t what, double value);
extern void bl_push_thumb_ext(const char *msg, size_t len);

static SRWLOCK g_ym_lock = SRWLOCK_INIT;
static char g_ym_sync_res[2048];
static size_t g_ym_sync_len = 0;
static char g_ym_pl_res[2048];
static size_t g_ym_pl_len = 0;
static char g_ym_wave_res[2048];
static size_t g_ym_wave_len = 0;
static char g_ym_lrc_res[2048];
static size_t g_ym_lrc_len = 0;
#define YM_TR_Q_CAP 32
static char g_ym_tr_q[YM_TR_Q_CAP][2048];
static int g_ym_tr_head = 0, g_ym_tr_tail = 0;
static char g_ym_uid[64];
static char g_ym_user[256];
static char g_ym_token[512];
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
    } else {
        char *src = NULL;
        size_t *slen = NULL;
        if (what == 51) { src = g_ym_sync_res; slen = &g_ym_sync_len; }
        else if (what == 52) { src = g_ym_pl_res; slen = &g_ym_pl_len; }
        else if (what == 54) { src = g_ym_wave_res; slen = &g_ym_wave_len; }
        else if (what == 55) { src = g_ym_lrc_res; slen = &g_ym_lrc_len; }
        if (src && slen && *slen > 0) {
            n = (*slen < cap) ? (uint64_t)*slen : cap;
            memcpy(out, src, (size_t)n);
            *slen = 0;
        }
    }
    ReleaseSRWLockExclusive(&g_ym_lock);
    return n;
}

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

static bool ym_cache_dir(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", base, MAX_PATH - 32);
    if (n > 0 && n < MAX_PATH - 32) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bloodPlayer", base);
        CreateDirectoryW(out, NULL);
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bloodPlayer\\streams", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    n = GetTempPathW(MAX_PATH - 32, base);
    if (n > 0 && n < MAX_PATH - 32) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%sbloodPlayer", base);
        CreateDirectoryW(out, NULL);
        _snwprintf_s(out, cap, _TRUNCATE, L"%sbloodPlayer\\streams", base);
        CreateDirectoryW(out, NULL);
        return true;
    }
    return false;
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

static void ym_extract_token(const char *raw, size_t len, char *out, size_t cap) {
    out[0] = '\0';
    if (!raw || len == 0 || cap == 0) return;
    char *tmp = (char *)malloc(len + 1);
    if (!tmp) return;
    memcpy(tmp, raw, len);
    tmp[len] = '\0';
    // Trim whitespace
    char *s = tmp;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    size_t sl = strlen(s);
    while (sl > 0 && (s[sl - 1] == ' ' || s[sl - 1] == '\t' || s[sl - 1] == '\r' || s[sl - 1] == '\n')) s[--sl] = '\0';
    // If user pasted full OAuth redirect URL, extract access_token=...
    const char *at = strstr(s, "access_token=");
    if (at) {
        s = (char *)(at + 13);
        char *amp = strchr(s, '&');
        if (amp) *amp = '\0';
        char *hash = strchr(s, '#');
        if (hash) *hash = '\0';
    }
    strncpy(out, s, cap - 1);
    out[cap - 1] = '\0';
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

static bool ym_curl_to_file(const char *url, const char *auth_tok, const char *post_body, const wchar_t *dst) {
    wchar_t sysdir[MAX_PATH];
    DWORD sn = GetSystemDirectoryW(sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(sysdir, MAX_PATH, L"C:\\Windows\\System32");
    wchar_t *wurl = ym_utf8_to_wide(url, strlen(url));
    if (!wurl) return false;
    wchar_t *wtok = (auth_tok && auth_tok[0]) ? ym_utf8_to_wide(auth_tok, strlen(auth_tok)) : NULL;
    wchar_t *wbody = (post_body && post_body[0]) ? ym_utf8_to_wide(post_body, strlen(post_body)) : NULL;

    wchar_t cmd[8192];
    if (wtok && wbody) {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 30 -H \"Authorization: OAuth %s\" -H \"X-Yandex-Music-Client: YandexMusicAndroid/24023621\" -X POST -d \"%s\" -o \"%s\" \"%s\"",
            sysdir, wtok, wbody, dst, wurl);
    } else if (wtok) {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 30 -H \"Authorization: OAuth %s\" -H \"X-Yandex-Music-Client: YandexMusicAndroid/24023621\" -o \"%s\" \"%s\"",
            sysdir, wtok, dst, wurl);
    } else {
        _snwprintf_s(cmd, 8192, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 10 --max-time 45 -o \"%s\" \"%s\"",
            sysdir, dst, wurl);
    }
    free(wurl); free(wtok); free(wbody);
    return ym_run_hidden(cmd) == 0;
}

static char *ym_read_file_all(const wchar_t *path, size_t *out_len) {
    FILE *f = _wfopen(path, L"rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    if (sz <= 0 || sz > 16 * 1024 * 1024) { fclose(f); return NULL; }
    fseek(f, 0, SEEK_SET);
    char *buf = (char *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t got = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[got] = '\0';
    if (out_len) *out_len = got;
    return buf;
}

// Tiny JSON string extractor: finds `"key":"value"` starting from `from`.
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
                if (*p == 'n' || *p == 'r' || *p == 't') out[o++] = ' ';
                else out[o++] = *p;
                p++;
            } else {
                out[o++] = *p++;
            }
        }
        out[o] = '\0';
        return (*p == '"') ? p + 1 : p;
    }
    return NULL;
}

// Tiny JSON integer extractor: finds `"key":12345` starting from `from`.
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

// Tiny XML tag extractor: `<tag>value</tag>`.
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

// Replace `%%` in Yandex coverUri with `400x400`.
static void format_cover_url(const char *cover_uri, char *out, size_t cap) {
    out[0] = '\0';
    if (!cover_uri || !cover_uri[0]) return;
    char tmp[512];
    const char *pct = strstr(cover_uri, "%%");
    if (pct) {
        size_t pre = (size_t)(pct - cover_uri);
        if (pre >= sizeof(tmp) - 16) return;
        memcpy(tmp, cover_uri, pre);
        snprintf(tmp + pre, sizeof(tmp) - pre, "400x400%s", pct + 2);
    } else {
        strncpy(tmp, cover_uri, sizeof(tmp) - 1);
        tmp[sizeof(tmp) - 1] = '\0';
    }
    snprintf(out, cap, "https://%s", tmp);
}

// Writes `id\ttitle\tartist\tdurationMs\tcoverUrl\n` lines from a JSON tracks array into `out_tsv`.
// Anchors on `"realId"`, which is unique to Track objects (Album objects never have `"realId"`).
static void write_tracks_tsv(const char *json, FILE *out_tsv) {
    const char *p = json;
    while ((p = strstr(p, "\"realId\"")) != NULL) {
        const char *next_tr = strstr(p + 8, "\"realId\"");
        const char *end = next_tr ? next_tr : (p + strlen(p));
        const char *obj_start = (p - json > 256) ? (p - 256) : json;
        const char *brace = p;
        while (brace > obj_start && *brace != '{') brace--;

        char id[64], title[512], artist[256], dur[64], cover[512];
        id[0] = title[0] = artist[0] = dur[0] = cover[0] = '\0';
        json_num(p, "realId", id, sizeof(id));
        if (!id[0]) json_num(brace, "id", id, sizeof(id));

        const char *tp = strstr(p, "\"title\"");
        if (tp && tp < end) json_str(tp, "title", title, sizeof(title));
        const char *ar = strstr(p, "\"artists\"");
        if (ar && ar < end) json_str(ar, "name", artist, sizeof(artist));
        const char *du = strstr(p, "\"durationMs\"");
        if (du && du < end) json_num(du, "durationMs", dur, sizeof(dur));
        const char *cv = strstr(p, "\"coverUri\"");
        if (cv && cv < end) json_str(cv, "coverUri", cover, sizeof(cover));

        if (id[0] && title[0] && dur[0] && strcmp(dur, "0") != 0) {
            char curl[600];
            format_cover_url(cover, curl, sizeof(curl));
            fprintf(out_tsv, "%s\t%s\t%s\t%s\t%s\n", id, title, artist, dur, curl);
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

typedef struct YmCovItem { char id[64]; char url[512]; } YmCovItem;
typedef struct YmCovBatch {
    YmCovItem items[150];
    int count;
    volatile LONG next;
    wchar_t cache_dir[MAX_PATH];
} YmCovBatch;

static DWORD WINAPI ym_cov_worker(LPVOID param) {
    YmCovBatch *b = (YmCovBatch *)param;
    for (;;) {
        LONG i = InterlockedIncrement(&b->next) - 1;
        if (i >= b->count) break;
        wchar_t *wid = ym_utf8_to_wide(b->items[i].id, strlen(b->items[i].id));
        if (!wid) continue;
        wchar_t dst[MAX_PATH];
        _snwprintf_s(dst, MAX_PATH, _TRUNCATE, L"%s\\ym_c_%s.jpg", b->cache_dir, wid);
        free(wid);
        WIN32_FILE_ATTRIBUTE_DATA fad;
        bool ok = GetFileAttributesExW(dst, GetFileExInfoStandard, &fad) && (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0);
        if (!ok) ok = ym_curl_to_file(b->items[i].url, NULL, NULL, dst);
        if (ok) {
            char dst_u8[MAX_PATH * 3];
            int dl = WideCharToMultiByte(CP_UTF8, 0, dst, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
            if (dl > 1) {
                char msg[1024];
                int mn = snprintf(msg, sizeof(msg), "ym:%s\nfile:%s", b->items[i].id, dst_u8);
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
    if (!b) { fclose(f); free(tsv); return 0; }
    wcsncpy(b->cache_dir, tsv, MAX_PATH - 1);
    for (int k = (int)wcslen(b->cache_dir) - 1; k >= 0; k--) {
        if (b->cache_dir[k] == L'\\' || b->cache_dir[k] == L'/') { b->cache_dir[k] = L'\0'; break; }
    }
    char line[2048];
    while (b->count < 150 && fgets(line, sizeof(line), f)) {
        size_t ll = strlen(line);
        while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = '\0';
        char *cols[5] = {0};
        int nc = 0;
        char *p = line;
        cols[nc++] = p;
        while (*p && nc < 5) { if (*p == '\t') { *p = '\0'; cols[nc++] = p + 1; } p++; }
        if (nc >= 5 && cols[0] && cols[0][0] && cols[4] && strncmp(cols[4], "https://", 8) == 0) {
            strncpy(b->items[b->count].id, cols[0], sizeof(b->items[0].id) - 1);
            strncpy(b->items[b->count].url, cols[4], sizeof(b->items[0].url) - 1);
            b->count++;
        }
    }
    fclose(f);
    free(tsv);
    if (b->count > 0) {
        HANDLE th[6];
        int spawned = 0;
        int want = (b->count < 6) ? b->count : 6;
        for (int i = 0; i < want; i++) {
            th[spawned] = CreateThread(NULL, 0, ym_cov_worker, b, 0, NULL);
            if (th[spawned]) spawned++;
        }
        if (spawned > 0) {
            WaitForMultipleObjects((DWORD)spawned, th, TRUE, INFINITE);
            for (int i = 0; i < spawned; i++) CloseHandle(th[i]);
        }
    }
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

static DWORD WINAPI ym_sync_thread(LPVOID param) {
    (void)param;
    ym_load_token();
    if (!g_ym_token[0]) { bl_push_event_ext(51, 1.0); return 0; }
    wchar_t cache_dir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH)) { bl_push_event_ext(51, 1.0); return 0; }
    if (!ym_ensure_account(cache_dir)) { bl_push_event_ext(51, 1.0); return 0; }

    // 1. Fetch playlists list
    char url[512];
    wchar_t tmp[MAX_PATH];
    wchar_t pl_tsv[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_pls.json", cache_dir);
    _snwprintf_s(pl_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_playlists.tsv", cache_dir);
    snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/list", g_ym_uid);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(pl_tsv, L"wb");
            if (tf) {
                const char *p = js;
                while ((p = strstr(p, "\"kind\"")) != NULL) {
                    char kind[64], title[512], cnt[32];
                    json_num(p, "kind", kind, sizeof(kind));
                    const char *nx = json_str(p, "title", title, sizeof(title));
                    if (!nx) break;
                    json_num(nx, "trackCount", cnt, sizeof(cnt));
                    if (kind[0] && title[0]) {
                        fprintf(tf, "%s\t%s\t%s\n", kind, title, cnt[0] ? cnt : "0");
                    }
                    p = nx;
                }
                fclose(tf);
            }
            free(js);
        }
    }

    // 2. Fetch liked track IDs -> resolve metadata in batches of 50
    wchar_t liked_tsv[MAX_PATH];
    _snwprintf_s(liked_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_liked.tsv", cache_dir);
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_likes.json", cache_dir);
    snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks", g_ym_uid);
    if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(liked_tsv, L"wb");
            if (tf) {
                char body[2048];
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
                    if (count >= 50) {
                        wchar_t ttmp[MAX_PATH];
                        _snwprintf_s(ttmp, MAX_PATH, _TRUNCATE, L"%s\\ym_tr.json", cache_dir);
                        if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                            char *tjs = ym_read_file_all(ttmp, NULL);
                            DeleteFileW(ttmp);
                            if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                        }
                        count = 0;
                        blen = snprintf(body, sizeof(body), "track-ids=");
                        // Cap initial sync to 150 liked tracks so it finishes in a few seconds
                        if (ftell(tf) > 16384) break;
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

    // 3. Fetch chart / new releases for Home shelves
    wchar_t new_tsv[MAX_PATH];
    _snwprintf_s(new_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_new.tsv", cache_dir);
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_chart.json", cache_dir);
    if (ym_curl_to_file("https://api.music.yandex.net/landing3/chart", g_ym_token, NULL, tmp)) {
        char *js = ym_read_file_all(tmp, NULL);
        DeleteFileW(tmp);
        if (js) {
            FILE *tf = _wfopen(new_tsv, L"wb");
            if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
            free(js);
        }
    }

    char dir_u8[MAX_PATH * 3];
    WideCharToMultiByte(CP_UTF8, 0, cache_dir, -1, dir_u8, (int)sizeof(dir_u8) - 1, NULL, NULL);
    char res[2048];
    int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : g_ym_uid, dir_u8);
    ym_set_buf(g_ym_sync_res, &g_ym_sync_len, sizeof(g_ym_sync_res), res, (rn > 0) ? (size_t)rn : 0);
    bl_push_event_ext(51, 0.0);
    ym_spawn_covers(liked_tsv);
    ym_spawn_covers(new_tsv);
    return 0;
}

typedef struct YmKindJob { char kind[64]; } YmKindJob;

static DWORD WINAPI ym_playlist_thread(LPVOID param) {
    YmKindJob *j = (YmKindJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (!g_ym_token[0] || !ym_cache_dir(cache_dir, MAX_PATH) || !ym_ensure_account(cache_dir)) {
        free(j);
        bl_push_event_ext(52, 1.0);
        return 0;
    }
    char url[512];
    wchar_t tmp[MAX_PATH];
    wchar_t out_tsv[MAX_PATH];
    wchar_t *wkind = ym_utf8_to_wide(j->kind, strlen(j->kind));
    if (!wkind) { free(j); bl_push_event_ext(52, 1.0); return 0; }
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\ym_pl_%s.json", cache_dir, wkind);
    _snwprintf_s(out_tsv, MAX_PATH, _TRUNCATE, L"%s\\ym_pl_%s.tsv", cache_dir, wkind);
    free(wkind);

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
    free(j);
    bl_push_event_ext(52, 1.0);
    return 0;
}

typedef struct YmTrackJob { char id[64]; int add; } YmTrackJob;

static DWORD WINAPI ym_fetch_thread(LPVOID param) {
    YmTrackJob *j = (YmTrackJob *)param;
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (!g_ym_token[0] || !ym_cache_dir(cache_dir, MAX_PATH)) {
        free(j);
        bl_push_event_ext(53, 1.0);
        return 0;
    }
    wchar_t *wid = ym_utf8_to_wide(j->id, strlen(j->id));
    if (!wid) { free(j); bl_push_event_ext(53, 1.0); return 0; }
    wchar_t mp3_w[MAX_PATH];
    _snwprintf_s(mp3_w, MAX_PATH, _TRUNCATE, L"%s\\ym_%s.mp3", cache_dir, wid);

    WIN32_FILE_ATTRIBUTE_DATA fad;
    bool cached = GetFileAttributesExW(mp3_w, GetFileExInfoStandard, &fad) && (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0);
    if (!cached) {
        char url[512];
        wchar_t di_w[MAX_PATH];
        _snwprintf_s(di_w, MAX_PATH, _TRUNCATE, L"%s\\ym_di_%s.json", cache_dir, wid);
        snprintf(url, sizeof(url), "https://api.music.yandex.net/tracks/%s/download-info", j->id);
        if (!ym_curl_to_file(url, g_ym_token, NULL, di_w)) {
            free(wid); free(j); bl_push_event_ext(53, 1.0); return 0;
        }
        char *di = ym_read_file_all(di_w, NULL);
        DeleteFileW(di_w);
        if (!di) { free(wid); free(j); bl_push_event_ext(53, 1.0); return 0; }

        char *info_url = (char *)calloc(1, 4096);
        char *u = (char *)calloc(1, 4096);
        if (!info_url || !u) { free(info_url); free(u); free(di); free(wid); free(j); bl_push_event_ext(53, 1.0); return 0; }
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
        free(u);
        free(di);
        if (!info_url[0]) { free(info_url); free(wid); free(j); bl_push_event_ext(53, 1.0); return 0; }

        wchar_t xml_w[MAX_PATH];
        _snwprintf_s(xml_w, MAX_PATH, _TRUNCATE, L"%s\\ym_xml_%s.xml", cache_dir, wid);
        bool got_xml = ym_curl_to_file(info_url, NULL, NULL, xml_w);
        free(info_url);
        if (!got_xml) {
            free(wid); free(j); bl_push_event_ext(53, 1.0); return 0;
        }
        char *xml = ym_read_file_all(xml_w, NULL);
        DeleteFileW(xml_w);
        if (!xml) { free(wid); free(j); bl_push_event_ext(53, 1.0); return 0; }

        char host[256], ts[64], s[256];
        char *path = (char *)calloc(1, 4096);
        char *sign_in = (char *)calloc(1, 4096);
        char *mp3_url = (char *)calloc(1, 4096);
        bool ok = path && sign_in && mp3_url &&
                  xml_tag(xml, "host", host, sizeof(host)) &&
                  xml_tag(xml, "path", path, 4096) &&
                  xml_tag(xml, "ts", ts, sizeof(ts)) &&
                  xml_tag(xml, "s", s, sizeof(s));
        free(xml);
        if (!ok || !path[0]) {
            free(path); free(sign_in); free(mp3_url);
            free(wid); free(j); bl_push_event_ext(53, 1.0); return 0;
        }

        snprintf(sign_in, 4096, "XGRlBW9FXlekgbPrRHuSiA%s%s", (path[0] == '/') ? path + 1 : path, s);
        char sig[33];
        if (!md5_hex(sign_in, strlen(sign_in), sig)) {
            free(path); free(sign_in); free(mp3_url);
            free(wid); free(j); bl_push_event_ext(53, 1.0); return 0;
        }
        snprintf(mp3_url, 4096, "https://%s/get-mp3/%s/%s%s", host, sig, ts, path);
        bool got_mp3 = ym_curl_to_file(mp3_url, NULL, NULL, mp3_w);
        free(path); free(sign_in); free(mp3_url);
        if (!got_mp3) {
            DeleteFileW(mp3_w);
            free(wid); free(j); bl_push_event_ext(53, 1.0); return 0;
        }
    }
    free(wid);

    char path_u8[MAX_PATH * 3];
    WideCharToMultiByte(CP_UTF8, 0, mp3_w, -1, path_u8, (int)sizeof(path_u8) - 1, NULL, NULL);
    char res[2048];
    int rn = snprintf(res, sizeof(res), "%s\nfile:%s", j->id, path_u8);
    ym_push_track(res, (rn > 0) ? (size_t)rn : 0);
    free(j);
    bl_push_event_ext(53, 0.0);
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

int32_t bl_ym_has_token(void) {
    ym_load_token();
    return g_ym_token[0] ? 1 : 0;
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
    HANDLE th = CreateThread(NULL, 0, ym_fetch_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(53, 1.0); }
}

static char g_ym_wave_last[64];
static volatile LONG g_ym_wave_gen = 0;

static DWORD WINAPI ym_wave_thread(LPVOID param) {
    int more = (int)(uintptr_t)param;
    LONG my_gen = more ? g_ym_wave_gen : InterlockedIncrement(&g_ym_wave_gen);
    ym_load_token();
    wchar_t cache_dir[MAX_PATH];
    if (!g_ym_token[0] || !ym_cache_dir(cache_dir, MAX_PATH)) {
        bl_push_event_ext(54, 1.0);
        return 0;
    }
    if (!more) g_ym_wave_last[0] = '\0';
    char url[512];
    if (more && g_ym_wave_last[0]) {
        snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks?queue=%s", g_ym_wave_last);
    } else {
        snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks");
    }
    wchar_t tmp[MAX_PATH];
    wchar_t wave_tsv[MAX_PATH];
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
            // Remember the last track ID in the batch so the next call continues seamlessly.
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
            WIN32_FILE_ATTRIBUTE_DATA fad;
            if (GetFileAttributesExW(wave_tsv, GetFileExInfoStandard, &fad) && (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0)) {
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

// Extracts a **closed** JSON string value across ALL occurrences of `"key"`,
// skipping `null` values and preserving real newlines (`\n` -> '\n').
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
        if (*p != '"') continue; // skips null, numbers, objects, arrays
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
        if (closed && o > 0) {
            out[o] = '\0';
            return true;
        }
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

// Strips YouTube noise: cuts at " | ", removes (...) and [...], trims whitespace.
static void strip_title_noise(const char *src, char *out, size_t cap) {
    size_t o = 0;
    int depth_paren = 0;
    int depth_brack = 0;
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

// Extracts primary artist before ',', ';', ' feat.', ' ft.', ' x ' (case-insensitive).
static void primary_artist_of(const char *artist, char *out, size_t cap) {
    strncpy(out, artist, cap - 1);
    out[cap - 1] = '\0';
    char *cut = NULL;
    char *p;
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

// If cleaned title contains " — ", " – ", or " - ", split into (artist, title).
static void split_artist_title(char *artist, size_t acap, char *title, size_t tcap) {
    const char *seps[3] = { " \xE2\x80\x94 ", " \xE2\x80\x93 ", " - " }; // " — ", " – ", " - "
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
            (void)tcap;
            return;
        }
    }
}

// Fast streaming curl for LRCLIB: polls the temp file every 100ms and aborts curl immediately
// as soon as a closed `syncedLyrics` string arrives (or `plainLyrics` after ~1.2s),
// avoiding the slow 15-25s trailing `hasWordSync` payload.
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
                free(buf);
                found = true;
                if (wait == WAIT_TIMEOUT) TerminateProcess(pi.hProcess, 0);
                break;
            }
            if ((GetTickCount() - t0) >= 1200 && json_str_multiline_all(buf, "plainLyrics", out_lyr, cap)) {
                free(buf);
                found = true;
                if (wait == WAIT_TIMEOUT) TerminateProcess(pi.hProcess, 0);
                break;
            }
            free(buf);
        }
        if (wait != WAIT_TIMEOUT) {
            GetExitCodeProcess(pi.hProcess, &exit_code);
            break;
        }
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
    wchar_t cache_dir[MAX_PATH];
    if (!ym_cache_dir(cache_dir, MAX_PATH) || !j->title[0]) {
        free(j);
        bl_push_event_ext(55, 1.0);
        return 0;
    }

    char clean_artist[256], clean_title[256], prim_artist[256];
    strip_title_noise(j->artist, clean_artist, sizeof(clean_artist));
    strip_title_noise(j->title, clean_title, sizeof(clean_title));
    split_artist_title(clean_artist, sizeof(clean_artist), clean_title, sizeof(clean_title));
    primary_artist_of(clean_artist, prim_artist, sizeof(prim_artist));

    char ea[768], ep[768], et[768];
    url_encode_utf8(clean_artist, ea, sizeof(ea));
    url_encode_utf8(prim_artist, ep, sizeof(ep));
    url_encode_utf8(clean_title, et, sizeof(et));

    wchar_t tmp[MAX_PATH], out_txt[MAX_PATH];
    _snwprintf_s(tmp, MAX_PATH, _TRUNCATE, L"%s\\lyrics.json", cache_dir);
    _snwprintf_s(out_txt, MAX_PATH, _TRUNCATE, L"%s\\lyrics.txt", cache_dir);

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
        if (lrc_curl_fast(urls[i], tmp, lyr, 65536)) {
            ok = true;
            break;
        }
    }

    if (ok && lyr[0]) {
        FILE *f = _wfopen(out_txt, L"wb");
        if (f) { fwrite(lyr, 1, strlen(lyr), f); fclose(f); }
        char p_u8[MAX_PATH * 3];
        int pl = WideCharToMultiByte(CP_UTF8, 0, out_txt, -1, p_u8, (int)sizeof(p_u8) - 1, NULL, NULL);
        if (pl > 1) {
            ym_set_buf(g_ym_lrc_res, &g_ym_lrc_len, sizeof(g_ym_lrc_res), p_u8, (size_t)(pl - 1));
            free(lyr); free(j);
            bl_push_event_ext(55, 0.0);
            return 0;
        }
    }
    free(lyr);
    free(j);
    bl_push_event_ext(55, 1.0);
    return 0;
}

void bl_fetch_lyrics(const uint8_t *artist, uint64_t an, const uint8_t *title, uint64_t tn) {
    if (!title || tn == 0) return;
    LyricsJob *j = (LyricsJob *)calloc(1, sizeof(LyricsJob));
    if (!j) return;
    if (artist && an > 0) {
        size_t ca = (an < sizeof(j->artist) - 1) ? (size_t)an : sizeof(j->artist) - 1;
        memcpy(j->artist, artist, ca);
        j->artist[ca] = '\0';
    }
    size_t ct = (tn < sizeof(j->title) - 1) ? (size_t)tn : sizeof(j->title) - 1;
    memcpy(j->title, title, ct);
    j->title[ct] = '\0';
    HANDLE th = CreateThread(NULL, 0, lyrics_thread, j, 0, NULL);
    if (th) CloseHandle(th);
    else { free(j); bl_push_event_ext(55, 1.0); }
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
