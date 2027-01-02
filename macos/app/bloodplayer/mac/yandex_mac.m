// Optional Yandex Music API client, LRCLIB fast lyrics fetcher, offline cache manager,
// and GitHub Releases auto-updater for macOS.
// Uses native /usr/bin/curl, CommonCrypto (MD5 + HMAC-SHA256), Foundation, and GCD — zero third-party deps.
// OAuth token is stored only in ~/Library/Application Support/bloodPlayer/ym_token.dat (never in state.json or logs).
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <time.h>

extern void bl_push_event_ext(int32_t what, double value);
extern void bl_push_thumb_ext(const char *msg, size_t len);

#define BLOOD_APP_VERSION "1.2.0"
#define BLOOD_UPDATE_REPO "Smolenskiy1/BloodPlayer"

// Event codes (kept distinct from macOS menu/nav codes 40..43 and yt-dlp codes 51..56):
//   61 = YM sync done
//   62 = YM playlist loaded
//   63 = YM track audio ready (id\nfile:path\nlossless\nexplicit)
//   64 = YM My Wave loaded (0.0 fresh, 2.0 append, 1.0 error)
//   65 = LRCLIB lyrics loaded
//   66 = YM catalog search loaded (query\ntsv_path)
//   67 = Auto-update check (1.0 update available, 0.0 up-to-date, -1.0 error)

static NSLock *g_ym_lock = nil;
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

#define YM_TR_Q_CAP 32
static char g_ym_tr_q[YM_TR_Q_CAP][2048];
static int g_ym_tr_head = 0, g_ym_tr_tail = 0;

static char g_ym_uid[64];
static char g_ym_user[256];
static char g_ym_token[512];
static char g_ym_wave_last[64];
static volatile int32_t g_ym_wave_gen = 0;
static volatile int32_t g_ym_anti_censor = 0;
static volatile int32_t g_ym_data_saver = 0;
static bool g_ym_loaded = false;

static NSLock *ym_lock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g_ym_lock = [[NSLock alloc] init]; });
    return g_ym_lock;
}

static void ym_set_buf(char *dst, size_t *dst_len, size_t cap, const char *s, size_t n) {
    [ym_lock() lock];
    size_t c = (n < cap - 1) ? n : cap - 1;
    if (c > 0) memcpy(dst, s, c);
    dst[c] = '\0';
    *dst_len = c;
    [ym_lock() unlock];
}

static void ym_push_track(const char *s, size_t n) {
    [ym_lock() lock];
    int next = (g_ym_tr_tail + 1) % YM_TR_Q_CAP;
    if (next != g_ym_tr_head) {
        size_t c = (n < sizeof(g_ym_tr_q[0]) - 1) ? n : sizeof(g_ym_tr_q[0]) - 1;
        if (c > 0) memcpy(g_ym_tr_q[g_ym_tr_tail], s, c);
        g_ym_tr_q[g_ym_tr_tail][c] = '\0';
        g_ym_tr_tail = next;
    }
    [ym_lock() unlock];
}

static void ym_push_album(const char *s, size_t n) {
    [ym_lock() lock];
    int next = (g_ym_album_tail + 1) % YM_ALBUM_Q_CAP;
    if (next != g_ym_album_head) {
        size_t c = (n < sizeof(g_ym_album_q[0]) - 1) ? n : sizeof(g_ym_album_q[0]) - 1;
        if (c > 0) memcpy(g_ym_album_q[g_ym_album_tail], s, c);
        g_ym_album_q[g_ym_album_tail][c] = '\0';
        g_ym_album_tail = next;
    }
    [ym_lock() unlock];
}

uint64_t bl_ym_result(int32_t what, uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    uint64_t n = 0;
    [ym_lock() lock];
    if (what == 63) {
        if (g_ym_tr_head != g_ym_tr_tail) {
            const char *s = g_ym_tr_q[g_ym_tr_head];
            size_t len = strlen(s);
            n = (len < cap) ? (uint64_t)len : cap;
            if (n > 0) memcpy(out, s, (size_t)n);
            g_ym_tr_head = (g_ym_tr_head + 1) % YM_TR_Q_CAP;
        }
    } else if (what == 69) {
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
        if (what == 61) { src = g_ym_sync_res; slen = &g_ym_sync_len; }
        else if (what == 62) { src = g_ym_pl_res; slen = &g_ym_pl_len; }
        else if (what == 64) { src = g_ym_wave_res; slen = &g_ym_wave_len; }
        else if (what == 65) { src = g_ym_lrc_res; slen = &g_ym_lrc_len; }
        else if (what == 66) { src = g_ym_search_res; slen = &g_ym_search_len; }
        else if (what == 67) { src = g_ym_upd_res; slen = &g_ym_upd_len; }
        else if (what == 68) { src = g_ym_artist_res; slen = &g_ym_artist_len; }
        if (src && slen && *slen > 0) {
            n = (*slen < cap) ? (uint64_t)*slen : cap;
            memcpy(out, src, (size_t)n);
            *slen = 0;
        }
    }
    [ym_lock() unlock];
    return n;
}

static NSString *ym_support_dir(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Application Support/bloodPlayer"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *ym_offline_dir(void) {
    NSString *dir = [ym_support_dir() stringByAppendingPathComponent:@"offline"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *ym_lyrics_cache_dir(void) {
    NSString *dir = [ym_support_dir() stringByAppendingPathComponent:@"lyrics_cache"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *ym_cache_root(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Caches/bloodPlayer"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *ym_cache_dir(void) {
    NSString *dir = [ym_cache_root() stringByAppendingPathComponent:@"streams"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static void ym_load_token(void) {
    if (g_ym_loaded) return;
    g_ym_loaded = true;
    NSString *path = [ym_support_dir() stringByAppendingPathComponent:@"ym_token.dat"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length == 0) return;
    size_t n = (data.length < sizeof(g_ym_token) - 1) ? data.length : sizeof(g_ym_token) - 1;
    memcpy(g_ym_token, data.bytes, n);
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
        if (strncasecmp(p, needle, nlen) == 0) return p;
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

    if (strncasecmp(s, "OAuth ", 6) == 0) s += 6;
    else if (strncasecmp(s, "Bearer ", 7) == 0) s += 7;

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

static uint64_t fnv1a_64(const char *s) {
    uint64_t h = 14695981039346656037ULL;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        h ^= (uint64_t)(*p);
        h *= 1099511628211ULL;
    }
    return h;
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

static bool ym_curl_to_file_client(const char *url, const char *auth_tok, const char *client_hdr, const char *post_body, NSString *dst) {
    if (!url || !url[0] || !dst) return false;
    @try {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
        NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObjects:
            @"-fsSL", @"--connect-timeout", @"10",
            @"--max-time", (auth_tok && auth_tok[0]) ? @"30" : @"60", nil];
        if (auth_tok && auth_tok[0]) {
            [args addObject:@"-H"];
            [args addObject:[NSString stringWithFormat:@"Authorization: OAuth %s", auth_tok]];
            [args addObject:@"-H"];
            [args addObject:[NSString stringWithFormat:@"X-Yandex-Music-Client: %s",
                (client_hdr && client_hdr[0]) ? client_hdr : "YandexMusicAndroid/24023621"]];
        }
        if (post_body && post_body[0]) {
            [args addObject:@"-X"];
            [args addObject:@"POST"];
            [args addObject:@"-d"];
            [args addObject:[NSString stringWithUTF8String:post_body]];
        }
        [args addObjectsFromArray:@[@"-o", dst, [NSString stringWithUTF8String:url]]];
        task.arguments = args;
        task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        task.standardError = [NSFileHandle fileHandleWithNullDevice];
        NSError *err = nil;
        if (![task launchAndReturnError:&err]) return false;
        [task waitUntilExit];
        return task.terminationStatus == 0;
    } @catch (NSException *ex) {
        (void)ex;
        return false;
    }
}

static bool ym_curl_to_file(const char *url, const char *auth_tok, const char *post_body, NSString *dst) {
    return ym_curl_to_file_client(url, auth_tok, NULL, post_body, dst);
}

static char *ym_read_file_all(NSString *path, size_t *out_len) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length == 0 || data.length > 32 * 1024 * 1024) return NULL;
    char *buf = (char *)malloc(data.length + 1);
    if (!buf) return NULL;
    memcpy(buf, data.bytes, data.length);
    buf[data.length] = '\0';
    if (out_len) *out_len = data.length;
    return buf;
}

static bool ym_file_nonempty(NSString *path) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    return attrs && [attrs fileSize] > 0;
}

static int64_t ym_dir_size(NSString *dir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:dir];
    int64_t total = 0;
    NSString *rel;
    while ((rel = [en nextObject])) {
        NSString *full = [dir stringByAppendingPathComponent:rel];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        if (attrs && [attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
            total += (int64_t)[attrs fileSize];
        }
    }
    return total;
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

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void md5_hex(const char *data, size_t len, char out_hex[33]) {
    unsigned char dig[CC_MD5_DIGEST_LENGTH];
    CC_MD5(data, (CC_LONG)len, dig);
    static const char hx[] = "0123456789abcdef";
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        out_hex[i * 2] = hx[(dig[i] >> 4) & 0xF];
        out_hex[i * 2 + 1] = hx[dig[i] & 0xF];
    }
    out_hex[32] = '\0';
}
#pragma clang diagnostic pop

static void hmac_sha256_b64(const char *key, const char *msg, char *out, size_t cap) {
    out[0] = '\0';
    unsigned char mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key, strlen(key), msg, strlen(msg), mac);
    NSData *d = [NSData dataWithBytes:mac length:sizeof(mac)];
    NSString *b64 = [d base64EncodedStringWithOptions:0];
    if (!b64) return;
    while ([b64 hasSuffix:@"="]) b64 = [b64 substringToIndex:b64.length - 1];
    const char *u = b64.UTF8String;
    if (u) { strncpy(out, u, cap - 1); out[cap - 1] = '\0'; }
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
        if (strcasecmp(val, "explicit") == 0) return true;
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

// Writes `id\ttitle\tartist\tdurationMs\tcoverUrl\texplicit\tlossless\tartistCoverUrl\tartistId\talbumId\talbumTitle\n` lines from JSON tracks array.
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

static bool ym_ensure_account(NSString *cacheDir) {
    if (g_ym_uid[0]) return true;
    NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_status.json"];
    if (!ym_curl_to_file("https://api.music.yandex.net/account/status", g_ym_token, NULL, tmp)) return false;
    char *js = ym_read_file_all(tmp, NULL);
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
    if (!js) return false;
    json_num(js, "uid", g_ym_uid, sizeof(g_ym_uid));
    json_str(js, "displayName", g_ym_user, sizeof(g_ym_user));
    if (!g_ym_user[0]) json_str(js, "login", g_ym_user, sizeof(g_ym_user));
    free(js);
    return g_ym_uid[0] != '\0';
}

static bool ym_is_valid_image_bytes(const uint8_t *b, size_t n) {
    if (!b || n < 4) return false;
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true; // JPEG
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return true; // PNG
    if (n >= 12 && memcmp(b, "RIFF", 4) == 0 && memcmp(b + 8, "WEBP", 4) == 0) return true; // WebP
    return false;
}

static bool ym_valid_cached_cover(NSString *path) {
    if (!path || path.length == 0) return false;
    FILE *f = fopen(path.fileSystemRepresentation, "rb");
    if (!f) return false;
    uint8_t hdr[12];
    size_t got = fread(hdr, 1, sizeof(hdr), f);
    fclose(f);
    if (ym_is_valid_image_bytes(hdr, got)) return true;
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    return false;
}

static NSURLSession *ym_cover_session(void) {
    static NSURLSession *s_session = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.HTTPMaximumConnectionsPerHost = 8;
        cfg.timeoutIntervalForRequest = 15.0;
        cfg.timeoutIntervalForResource = 30.0;
        cfg.URLCache = nil;
        s_session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return s_session;
}

static bool ym_download_cover_url(NSString *urlStr, NSString *dst) {
    if (!urlStr || !dst || ![urlStr hasPrefix:@"https://"]) return false;
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return false;
    __block NSData *imgData = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [ym_cover_session() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (!err && data && data.length >= 12 && [resp isKindOfClass:[NSHTTPURLResponse class]]) {
            NSInteger code = ((NSHTTPURLResponse *)resp).statusCode;
            if (code == 200 && ym_is_valid_image_bytes((const uint8_t *)data.bytes, data.length)) {
                imgData = data;
            }
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(16 * NSEC_PER_SEC)));
    if (timedOut != 0) {
        [task cancel];
        return false;
    }
    if (!imgData) return false;
    return [imgData writeToFile:dst atomically:YES] ? true : false;
}

static void ym_spawn_covers(NSString *tsvPath) {
    NSString *cacheDir = ym_cache_dir();
    NSString *offlineDir = ym_offline_dir();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *raw = [NSString stringWithContentsOfFile:tsvPath encoding:NSUTF8StringEncoding error:nil];
            if (!raw || raw.length == 0) return;
            NSMutableArray<NSArray<NSString *> *> *trackItems = [NSMutableArray array];
            NSMutableArray<NSArray<NSString *> *> *artistItems = [NSMutableArray array];
            NSMutableSet<NSString *> *seenTracks = [NSMutableSet set];
            NSMutableSet<NSString *> *seenArtistUrls = [NSMutableSet set];
            for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
                NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                if (t.length == 0) continue;
                NSArray<NSString *> *cols = [t componentsSeparatedByString:@"\t"];
                if (cols.count >= 5 && cols[0].length > 0 && [cols[4] hasPrefix:@"https://"]) {
                    if (trackItems.count < 4000 && ![seenTracks containsObject:cols[0]]) {
                        [seenTracks addObject:cols[0]];
                        [trackItems addObject:@[[NSString stringWithFormat:@"ym:%@", cols[0]],
                                                [NSString stringWithFormat:@"ym_c_%@.jpg", cols[0]],
                                                cols[4]]];
                    }
                }
                if (cols.count >= 8 && cols[0].length > 0 && [cols[7] hasPrefix:@"https://"]) {
                    if (artistItems.count < 40 && ![seenArtistUrls containsObject:cols[7]]) {
                        [seenArtistUrls addObject:cols[7]];
                        [artistItems addObject:@[[NSString stringWithFormat:@"ym:ar:%@", cols[0]],
                                                 [NSString stringWithFormat:@"ym_ar_%@.jpg", cols[0]],
                                                 cols[7]]];
                    }
                }
            }
            NSMutableArray<NSArray<NSString *> *> *items = [NSMutableArray arrayWithCapacity:trackItems.count + artistItems.count];
            [items addObjectsFromArray:trackItems];
            [items addObjectsFromArray:artistItems];
            if (items.count == 0) return;
            dispatch_semaphore_t sem = dispatch_semaphore_create(8);
            for (NSArray<NSString *> *triple in items) {
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    @autoreleasepool {
                        NSString *key = triple[0];
                        NSString *fname = triple[1];
                        NSString *url = triple[2];
                        NSString *offDst = [offlineDir stringByAppendingPathComponent:fname];
                        NSString *dst = [cacheDir stringByAppendingPathComponent:fname];
                        if ([fname hasPrefix:@"ym_c_"] && ym_valid_cached_cover(offDst)) {
                            NSString *msg = [NSString stringWithFormat:@"%@\nfile:%@", key, offDst];
                            const char *u = msg.UTF8String;
                            if (u) bl_push_thumb_ext(u, strlen(u));
                        } else {
                            bool ok = ym_valid_cached_cover(dst);
                            if (!ok) ok = ym_download_cover_url(url, dst);
                            if (ok) {
                                NSString *msg = [NSString stringWithFormat:@"%@\nfile:%@", key, dst];
                                const char *u = msg.UTF8String;
                                if (u) bl_push_thumb_ext(u, strlen(u));
                            }
                        }
                    }
                    dispatch_semaphore_signal(sem);
                });
            }
        }
    });
}

static void ym_spawn_playlist_covers(NSString *plTsvPath) {
    NSString *cacheDir = ym_cache_dir();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *raw = [NSString stringWithContentsOfFile:plTsvPath encoding:NSUTF8StringEncoding error:nil];
            if (!raw || raw.length == 0) return;
            NSMutableArray<NSArray<NSString *> *> *items = [NSMutableArray array];
            for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
                NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                if (t.length == 0) continue;
                NSArray<NSString *> *cols = [t componentsSeparatedByString:@"\t"];
                if (cols.count >= 4 && cols[0].length > 0 && [cols[3] hasPrefix:@"https://"]) {
                    [items addObject:@[cols[0], cols[3]]];
                }
            }
            if (items.count == 0) return;
            dispatch_semaphore_t sem = dispatch_semaphore_create(4);
            for (NSArray<NSString *> *pair in items) {
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    @autoreleasepool {
                        NSString *kind = pair[0];
                        NSString *url = pair[1];
                        NSString *dst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_pl_%@.jpg", kind]];
                        bool ok = ym_valid_cached_cover(dst);
                        if (!ok) ok = ym_download_cover_url(url, dst);
                        if (ok) {
                        NSString *msg = [NSString stringWithFormat:@"ym:pl:%@\nfile:%@", kind, dst];
                        const char *u = msg.UTF8String;
                        if (u) bl_push_thumb_ext(u, strlen(u));
                    }
                }
                dispatch_semaphore_signal(sem);
            });
        }
    }
});
}

static _Atomic bool g_ym_off_cov_running = false;

static void ym_spawn_offline_covers(void) {
    bool expected = false;
    if (!__c11_atomic_compare_exchange_strong(&g_ym_off_cov_running, &expected, true, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
        return;
    }
    NSString *offlineDir = ym_offline_dir();
    NSString *cacheDir = ym_cache_dir();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:offlineDir error:nil];
            NSMutableSet<NSString *> *offIds = [NSMutableSet set];
            for (NSString *name in items) {
                if (![name hasPrefix:@"ym_"]) continue;
                NSString *ext = [[name pathExtension] lowercaseString];
                if (![ext isEqualToString:@"flac"] && ![ext isEqualToString:@"m4a"] && ![ext isEqualToString:@"mp3"]) continue;
                NSString *stem = [name stringByDeletingPathExtension];
                if (stem.length <= 3) continue;
                NSString *tid = [stem substringFromIndex:3];
                if (tid.length > 0) [offIds addObject:tid];
            }
            if (offIds.count == 0) {
                __c11_atomic_store(&g_ym_off_cov_running, false, __ATOMIC_SEQ_CST);
                return;
            }
            NSMutableDictionary<NSString *, NSString *> *urlMap = [NSMutableDictionary dictionary];
            for (NSString *name in items) {
                if (![name hasSuffix:@".tsv"] || [name isEqualToString:@"ym_playlists.tsv"]) continue;
                NSString *tsvPath = [offlineDir stringByAppendingPathComponent:name];
                NSString *raw = [NSString stringWithContentsOfFile:tsvPath encoding:NSUTF8StringEncoding error:nil];
                if (!raw || raw.length == 0) continue;
                for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
                    NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                    if (t.length == 0) continue;
                    NSArray<NSString *> *cols = [t componentsSeparatedByString:@"\t"];
                    if (cols.count >= 5 && cols[0].length > 0 && [offIds containsObject:cols[0]] && [cols[4] hasPrefix:@"https://"]) {
                        if (!urlMap[cols[0]]) urlMap[cols[0]] = cols[4];
                    }
                }
            }
            NSMutableArray<NSArray<NSString *> *> *toDownload = [NSMutableArray array];
            NSMutableArray<NSString *> *unresolvedIds = [NSMutableArray array];
            for (NSString *tid in offIds) {
                NSString *fname = [NSString stringWithFormat:@"ym_c_%@.jpg", tid];
                NSString *offDst = [offlineDir stringByAppendingPathComponent:fname];
                NSString *cacheDst = [cacheDir stringByAppendingPathComponent:fname];
                if (ym_valid_cached_cover(offDst)) {
                    NSString *msg = [NSString stringWithFormat:@"ym:%@\nfile:%@", tid, offDst];
                    const char *u = msg.UTF8String;
                    if (u) bl_push_thumb_ext(u, strlen(u));
                } else if (ym_valid_cached_cover(cacheDst)) {
                    NSData *d = [NSData dataWithContentsOfFile:cacheDst];
                    if (d && [d writeToFile:offDst atomically:YES]) {
                        NSString *msg = [NSString stringWithFormat:@"ym:%@\nfile:%@", tid, offDst];
                        const char *u = msg.UTF8String;
                        if (u) bl_push_thumb_ext(u, strlen(u));
                    } else if (urlMap[tid]) {
                        [toDownload addObject:@[tid, offDst, urlMap[tid]]];
                    }
                } else if (urlMap[tid]) {
                    [toDownload addObject:@[tid, offDst, urlMap[tid]]];
                } else {
                    [unresolvedIds addObject:tid];
                }
            }
            ym_load_token();
            if (unresolvedIds.count > 0 && g_ym_token[0]) {
                NSMutableSet<NSString *> *unresolvedSet = [NSMutableSet setWithArray:unresolvedIds];
                for (NSUInteger i = 0; i < unresolvedIds.count; i += 100) {
                    NSUInteger end = MIN(i + 100, unresolvedIds.count);
                    NSMutableString *body = [NSMutableString stringWithString:@"track-ids="];
                    for (NSUInteger j = i; j < end; j++) {
                        if (j > i) [body appendString:@","];
                        [body appendString:unresolvedIds[j]];
                    }
                    NSString *jtmp = [cacheDir stringByAppendingPathComponent:@"ym_off_tr.json"];
                    if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body.UTF8String, jtmp)) {
                        char *js = ym_read_file_all(jtmp, NULL);
                        [fm removeItemAtPath:jtmp error:nil];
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
                                        NSString *urlStr = [NSString stringWithUTF8String:jurl];
                                        if (oid[0]) {
                                            NSString *os = [NSString stringWithUTF8String:oid];
                                            if (os && [unresolvedSet containsObject:os]) {
                                                [unresolvedSet removeObject:os];
                                                NSString *offDst = [offlineDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_c_%@.jpg", os]];
                                                [toDownload addObject:@[os, offDst, urlStr]];
                                            }
                                        }
                                        if (rid[0]) {
                                            NSString *rs = [NSString stringWithUTF8String:rid];
                                            if (rs && [unresolvedSet containsObject:rs]) {
                                                [unresolvedSet removeObject:rs];
                                                NSString *offDst = [offlineDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_c_%@.jpg", rs]];
                                                [toDownload addObject:@[rs, offDst, urlStr]];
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
            if (toDownload.count > 0) {
                dispatch_semaphore_t sem = dispatch_semaphore_create(8);
                dispatch_group_t grp = dispatch_group_create();
                for (NSArray<NSString *> *triple in toDownload) {
                    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                    dispatch_group_async(grp, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        @autoreleasepool {
                            NSString *tid = triple[0];
                            NSString *offDst = triple[1];
                            NSString *url = triple[2];
                            bool ok = ym_valid_cached_cover(offDst);
                            if (!ok) ok = ym_download_cover_url(url, offDst);
                            if (ok) {
                                NSString *msg = [NSString stringWithFormat:@"ym:%@\nfile:%@", tid, offDst];
                                const char *u = msg.UTF8String;
                                if (u) bl_push_thumb_ext(u, strlen(u));
                            }
                        }
                        dispatch_semaphore_signal(sem);
                    });
                }
                dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);
            }
            __c11_atomic_store(&g_ym_off_cov_running, false, __ATOMIC_SEQ_CST);
        }
    });
}

// Finds an existing local audio file for a YM track ID (checks offline/ first, then streams/).
static NSString *ym_find_local_track(NSString *tid, int *out_lossless) {
    NSArray<NSString *> *dirs = @[ym_offline_dir(), ym_cache_dir()];
    NSArray<NSString *> *exts = @[@"flac", @"m4a", @"mp3"];
    for (NSString *d in dirs) {
        for (NSString *ext in exts) {
            NSString *p = [d stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.%@", tid, ext]];
            if (ym_file_nonempty(p)) {
                if (out_lossless) *out_lossless = [ext isEqualToString:@"flac"] ? 1 : 0;
                return p;
            }
        }
    }
    return nil;
}

// Anti-censorship (Level 1): if enabled and track isn't explicit, search for an explicit alternative.
static NSString *ym_resolve_explicit_id(NSString *tid, NSString *cacheDir, int *out_explicit) {
    if (!g_ym_anti_censor) return tid;
    NSString *trTmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_meta_%@.json", tid]];
    char body[128];
    snprintf(body, sizeof(body), "track-ids=%s", tid.UTF8String);
    if (!ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, trTmp)) return tid;
    char *js = ym_read_file_all(trTmp, NULL);
    [[NSFileManager defaultManager] removeItemAtPath:trTmp error:nil];
    if (!js) return tid;
    if (range_has_explicit(js, js + strlen(js))) {
        if (out_explicit) *out_explicit = 1;
        free(js);
        return tid;
    }
    char title[256], artist[256];
    title[0] = artist[0] = '\0';
    json_str(js, "title", title, sizeof(title));
    const char *ar = strstr(js, "\"artists\"");
    if (ar) json_str(ar, "name", artist, sizeof(artist));
    free(js);
    if (!title[0]) return tid;

    char query[512], enc[1536], url[2048];
    snprintf(query, sizeof(query), "%s %s", artist, title);
    url_encode_utf8(query, enc, sizeof(enc));
    snprintf(url, sizeof(url), "https://api.music.yandex.net/search?type=track&text=%s&page=0", enc);
    NSString *srTmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ac_%@.json", tid]];
    if (!ym_curl_to_file(url, g_ym_token, NULL, srTmp)) return tid;
    char *sjs = ym_read_file_all(srTmp, NULL);
    [[NSFileManager defaultManager] removeItemAtPath:srTmp error:nil];
    if (!sjs) return tid;

    NSString *found = tid;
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
        if (cand_id[0] && cand_title[0] && strcasecmp(cand_title, title) == 0 && range_has_explicit(obj, end)) {
            found = [NSString stringWithUTF8String:cand_id] ?: tid;
            if (out_explicit) *out_explicit = 1;
            break;
        }
        p += 8;
    }
    free(sjs);
    return found;
}

// Downloads track audio into `destDir`, preferring lossless FLAC via `/get-file-info` (HMAC-SHA256)
// and falling back cleanly to 320 kbps MP3 via `/download-info` (MD5).
static NSString *ym_download_track_to(NSString *tid, NSString *destDir, NSString *cacheDir, int *out_lossless, int *out_explicit) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *fetchId = ym_resolve_explicit_id(tid, cacheDir, out_explicit);
    int cachedLossless = 0;
    NSString *existing = ym_find_local_track(fetchId, &cachedLossless);
    if (existing) {
        if ([destDir isEqualToString:ym_offline_dir()] && ![existing hasPrefix:destDir]) {
            NSString *ext = [existing pathExtension];
            NSString *target = [destDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.%@", tid, ext]];
            [fm removeItemAtPath:target error:nil];
            if ([fm copyItemAtPath:existing toPath:target error:nil]) {
                if (out_lossless) *out_lossless = cachedLossless;
                return target;
            }
        }
        if (out_lossless) *out_lossless = cachedLossless;
        return existing;
    }

    // 1. Try lossless FLAC via /get-file-info (HMAC-SHA256) — skipped in Data Saver mode
    if (!g_ym_data_saver) {
    long long ts = (long long)time(NULL);
    char sign_raw[256], sign_b64[128], sign_enc[256], fi_url[1024];
    snprintf(sign_raw, sizeof(sign_raw), "%lld%slosslessflacaacmp3raw", ts, fetchId.UTF8String);
    hmac_sha256_b64("kzqU4XhfCaY6B6JTHODeq5", sign_raw, sign_b64, sizeof(sign_b64));
    url_encode_utf8(sign_b64, sign_enc, sizeof(sign_enc));
    snprintf(fi_url, sizeof(fi_url),
        "https://api.music.yandex.net/get-file-info?ts=%lld&trackId=%s&quality=lossless&codecs=flac,aac,mp3&transports=raw&sign=%s",
        ts, fetchId.UTF8String, sign_enc);

    NSString *fiPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_fi_%@.json", tid]];
    if (ym_curl_to_file_client(fi_url, g_ym_token, "YandexMusicDesktopAppWindows/5.13.2", NULL, fiPath)) {
        char *fi = ym_read_file_all(fiPath, NULL);
        [fm removeItemAtPath:fiPath error:nil];
        if (fi) {
            char codec[32];
            char *dl_url = (char *)calloc(1, 4096);
            if (dl_url) {
                codec[0] = '\0';
                json_str(fi, "codec", codec, sizeof(codec));
                json_str(fi, "url", dl_url, 4096);
                if (dl_url[0] && strncmp(dl_url, "https://", 8) == 0) {
                    NSString *ext = @"mp3";
                    int is_flac = 0;
                    if (strstr(codec, "flac") != NULL) { ext = @"flac"; is_flac = 1; }
                    else if (strstr(codec, "aac") != NULL) { ext = @"m4a"; }
                    NSString *dst = [destDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.%@", tid, ext]];
                    if (ym_curl_to_file(dl_url, NULL, NULL, dst) && ym_file_nonempty(dst)) {
                        free(dl_url);
                        free(fi);
                        if (out_lossless) *out_lossless = is_flac;
                        return dst;
                    }
                    [fm removeItemAtPath:dst error:nil];
                }
                free(dl_url);
            }
            free(fi);
        }
    }
    }

    // 2. Fallback: legacy MD5 MP3 320 kbps via /tracks/<id>/download-info
    NSString *mp3Path = [destDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.mp3", tid]];
    char url[512];
    NSString *diPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_di_%@.json", tid]];
    snprintf(url, sizeof(url), "https://api.music.yandex.net/tracks/%s/download-info", fetchId.UTF8String);
    if (!ym_curl_to_file(url, g_ym_token, NULL, diPath)) return nil;
    char *di = ym_read_file_all(diPath, NULL);
    [fm removeItemAtPath:diPath error:nil];
    if (!di) return nil;

    char *info_url = (char *)calloc(1, 4096);
    char *u = (char *)calloc(1, 4096);
    if (!info_url || !u) { free(info_url); free(u); free(di); return nil; }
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
    if (!info_url[0]) { free(info_url); return nil; }

    NSString *xmlPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_xml_%@.xml", tid]];
    bool got_xml = ym_curl_to_file(info_url, NULL, NULL, xmlPath);
    free(info_url);
    if (!got_xml) return nil;
    char *xml = ym_read_file_all(xmlPath, NULL);
    [fm removeItemAtPath:xmlPath error:nil];
    if (!xml) return nil;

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
    if (!ok || !path[0]) { free(path); free(sign_in); free(mp3_url); return nil; }
    snprintf(sign_in, 4096, "XGRlBW9FXlekgbPrRHuSiA%s%s", (path[0] == '/') ? path + 1 : path, s);
    char sig[33];
    md5_hex(sign_in, strlen(sign_in), sig);
    snprintf(mp3_url, 4096, "https://%s/get-mp3/%s/%s%s", host, sig, ts_s, path);
    bool got_mp3 = ym_curl_to_file(mp3_url, NULL, NULL, mp3Path);
    free(path); free(sign_in); free(mp3_url);
    if (!got_mp3 || !ym_file_nonempty(mp3Path)) {
        [fm removeItemAtPath:mp3Path error:nil];
        return nil;
    }
    if (out_lossless) *out_lossless = 0;
    return mp3Path;
}

static void ym_do_sync(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            NSString *offlineDir = ym_offline_dir();
            if (!g_ym_token[0]) { bl_push_event_ext(61, 1.0); return; }
            NSString *cacheDir = ym_cache_dir();
            if (!ym_ensure_account(cacheDir)) {
                // Offline fallback: if cached TSVs exist in offlineDir, still report success
                NSString *likedOffline = [offlineDir stringByAppendingPathComponent:@"ym_liked.tsv"];
                NSString *plsOffline = [offlineDir stringByAppendingPathComponent:@"ym_playlists.tsv"];
                if (ym_file_nonempty(likedOffline) || ym_file_nonempty(plsOffline)) {
                    char res[2048];
                    int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : "Офлайн", offlineDir.UTF8String);
                    ym_set_buf(g_ym_sync_res, &g_ym_sync_len, sizeof(g_ym_sync_res), res, (rn > 0) ? (size_t)rn : 0);
                    bl_push_event_ext(61, 0.0);
                    return;
                }
                bl_push_event_ext(61, 1.0);
                return;
            }
            NSFileManager *fm = [NSFileManager defaultManager];

            // 1. Playlists list -> persist in offlineDir
            char url[512];
            NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_pls.json"];
            NSString *plTsv = [offlineDir stringByAppendingPathComponent:@"ym_playlists.tsv"];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/list", g_ym_uid);
            if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
                char *js = ym_read_file_all(tmp, NULL);
                [fm removeItemAtPath:tmp error:nil];
                if (js) {
                    FILE *tf = fopen(plTsv.UTF8String, "wb");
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

            // 2. Liked track IDs -> resolve ALL tracks in batches of 100 (no 150-track cap!)
            NSString *likedTsv = [offlineDir stringByAppendingPathComponent:@"ym_liked.tsv"];
            NSString *likesTmp = [cacheDir stringByAppendingPathComponent:@"ym_likes.json"];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks", g_ym_uid);
            if (ym_curl_to_file(url, g_ym_token, NULL, likesTmp)) {
                char *js = ym_read_file_all(likesTmp, NULL);
                [fm removeItemAtPath:likesTmp error:nil];
                if (js) {
                    FILE *tf = fopen(likedTsv.UTF8String, "wb");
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
                                NSString *ttmp = [cacheDir stringByAppendingPathComponent:@"ym_tr.json"];
                                if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                                    char *tjs = ym_read_file_all(ttmp, NULL);
                                    [fm removeItemAtPath:ttmp error:nil];
                                    if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                                }
                                count = 0;
                                blen = snprintf(body, sizeof(body), "track-ids=");
                            }
                        }
                        if (count > 0) {
                            NSString *ttmp = [cacheDir stringByAppendingPathComponent:@"ym_tr.json"];
                            if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                                char *tjs = ym_read_file_all(ttmp, NULL);
                                [fm removeItemAtPath:ttmp error:nil];
                                if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                            }
                        }
                        fclose(tf);
                    }
                    free(js);
                }
            }

            // 3. Chart / new releases for Home shelves (cache-busted so it always refreshes)
            NSString *newTsv = [offlineDir stringByAppendingPathComponent:@"ym_new.tsv"];
            NSString *chartTmp = [cacheDir stringByAppendingPathComponent:@"ym_chart.json"];
            char chart_url[160];
            snprintf(chart_url, sizeof(chart_url), "https://api.music.yandex.net/landing3/chart?ts=%lld", (long long)time(NULL));
            if (ym_curl_to_file(chart_url, g_ym_token, NULL, chartTmp)) {
                char *js = ym_read_file_all(chartTmp, NULL);
                [fm removeItemAtPath:chartTmp error:nil];
                if (js) {
                    FILE *tf = fopen(newTsv.UTF8String, "wb");
                    if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                    free(js);
                }
            }

            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : g_ym_uid, offlineDir.UTF8String);
            ym_set_buf(g_ym_sync_res, &g_ym_sync_len, sizeof(g_ym_sync_res), res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(61, 0.0);
            ym_spawn_playlist_covers(plTsv);
            ym_spawn_covers(likedTsv);
            ym_spawn_covers(newTsv);
            ym_spawn_offline_covers();
        }
    });
}

int32_t bl_ym_has_token(void) {
    ym_load_token();
    return g_ym_token[0] ? 1 : 0;
}

void bl_ym_set_anticensor(int32_t on) {
    g_ym_anti_censor = on ? 1 : 0;
}

void bl_ym_set_datasaver(int32_t on) {
    g_ym_data_saver = on ? 1 : 0;
}

int32_t bl_is_dark(void) {
    @autoreleasepool {
        NSAppearance *app = [NSApp effectiveAppearance];
        NSAppearanceName match = [app bestMatchFromAppearancesWithNames:@[NSAppearanceNameDarkAqua, NSAppearanceNameAqua]];
        if (!match) return 1;
        return [match isEqualToString:NSAppearanceNameDarkAqua] ? 1 : 0;
    }
}

int32_t bl_ym_set_token(const uint8_t *raw, uint64_t n) {
    char tok[512];
    ym_extract_token((const char *)raw, (size_t)n, tok, sizeof(tok));
    if (!tok[0]) return 0;
    NSString *path = [ym_support_dir() stringByAppendingPathComponent:@"ym_token.dat"];
    NSData *data = [NSData dataWithBytes:tok length:strlen(tok)];
    if (![data writeToFile:path atomically:YES]) return 0;
    strncpy(g_ym_token, tok, sizeof(g_ym_token) - 1);
    g_ym_token[sizeof(g_ym_token) - 1] = '\0';
    g_ym_loaded = true;
    g_ym_uid[0] = '\0';
    g_ym_user[0] = '\0';
    ym_do_sync();
    return 1;
}

void bl_ym_logout(void) {
    g_ym_token[0] = '\0';
    g_ym_uid[0] = '\0';
    g_ym_user[0] = '\0';
    g_ym_loaded = true;
    NSString *path = [ym_support_dir() stringByAppendingPathComponent:@"ym_token.dat"];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
}

void bl_ym_sync(void) {
    ym_do_sync();
}

void bl_ym_playlist(const uint8_t *kind, uint64_t n) {
    if (!kind || n == 0) return;
    NSString *kindStr = [[NSString alloc] initWithBytes:kind length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!kindStr || kindStr.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            NSString *cacheDir = ym_cache_dir();
            NSString *offlineDir = ym_offline_dir();
            NSString *outTsv = [offlineDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_pl_%@.tsv", kindStr]];
            if (g_ym_token[0] && ym_ensure_account(cacheDir)) {
                NSString *tmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_pl_%@.json", kindStr]];
                char url[512];
                snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/%s", g_ym_uid, kindStr.UTF8String);
                if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
                    char *js = ym_read_file_all(tmp, NULL);
                    [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
                    if (js) {
                        char ptitle[512];
                        json_str(js, "title", ptitle, sizeof(ptitle));
                        FILE *tf = fopen(outTsv.UTF8String, "wb");
                        if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                        free(js);
                        char res[2048];
                        int rn = snprintf(res, sizeof(res), "%s\n%s\n%s",
                            kindStr.UTF8String, ptitle[0] ? ptitle : "Плейлист", outTsv.UTF8String);
                        ym_set_buf(g_ym_pl_res, &g_ym_pl_len, sizeof(g_ym_pl_res), res, (rn > 0) ? (size_t)rn : 0);
                        bl_push_event_ext(62, 0.0);
                        ym_spawn_covers(outTsv);
                        return;
                    }
                }
            }
            // Offline fallback: return cached TSV if available
            if (ym_file_nonempty(outTsv)) {
                char res[2048];
                int rn = snprintf(res, sizeof(res), "%s\nПлейлист\n%s", kindStr.UTF8String, outTsv.UTF8String);
                ym_set_buf(g_ym_pl_res, &g_ym_pl_len, sizeof(g_ym_pl_res), res, (rn > 0) ? (size_t)rn : 0);
                bl_push_event_ext(62, 0.0);
                ym_spawn_covers(outTsv);
                return;
            }
            bl_push_event_ext(62, 1.0);
        }
    });
}

void bl_ym_fetch(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    NSString *tid = [[NSString alloc] initWithBytes:track_id length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!tid || tid.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            int is_lossless = 0, is_explicit = 0;
            NSString *local = ym_find_local_track(tid, &is_lossless);
            if (!local) {
                if (!g_ym_token[0]) { bl_push_event_ext(63, 1.0); return; }
                local = ym_download_track_to(tid, ym_cache_dir(), ym_cache_dir(), &is_lossless, &is_explicit);
            }
            if (!local) { bl_push_event_ext(63, 1.0); return; }
            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\nfile:%s\n%d\n%d", tid.UTF8String, local.UTF8String, is_lossless, is_explicit);
            ym_push_track(res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(63, 0.0);
        }
    });
}

void bl_ym_download_offline(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    NSString *tid = [[NSString alloc] initWithBytes:track_id length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!tid || tid.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ym_load_token();
            if (!g_ym_token[0]) { bl_push_event_ext(63, 1.0); return; }
            int is_lossless = 0, is_explicit = 0;
            NSString *local = ym_download_track_to(tid, ym_offline_dir(), ym_cache_dir(), &is_lossless, &is_explicit);
            if (!local) { bl_push_event_ext(63, 1.0); return; }
            NSString *cfname = [NSString stringWithFormat:@"ym_c_%@.jpg", tid];
            NSString *offCov = [ym_offline_dir() stringByAppendingPathComponent:cfname];
            NSString *cacheCov = [ym_cache_dir() stringByAppendingPathComponent:cfname];
            if (!ym_valid_cached_cover(offCov) && ym_valid_cached_cover(cacheCov)) {
                NSData *d = [NSData dataWithContentsOfFile:cacheCov];
                if (d && [d writeToFile:offCov atomically:YES]) {
                    NSString *tmsg = [NSString stringWithFormat:@"ym:%@\nfile:%@", tid, offCov];
                    const char *tu = tmsg.UTF8String;
                    if (tu) bl_push_thumb_ext(tu, strlen(tu));
                }
            }
            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\nfile:%s\n%d\n%d", tid.UTF8String, local.UTF8String, is_lossless, is_explicit);
            ym_push_track(res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(63, 2.0);
        }
    });
}

void bl_ym_wave(int32_t more) {
    int32_t my_gen = more ? g_ym_wave_gen : __sync_add_and_fetch(&g_ym_wave_gen, 1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            NSString *cacheDir = ym_cache_dir();
            if (!g_ym_token[0]) { bl_push_event_ext(64, 1.0); return; }
            if (!more) g_ym_wave_last[0] = '\0';
            char url[512];
            if (more && g_ym_wave_last[0]) {
                snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks?queue=%s", g_ym_wave_last);
            } else {
                snprintf(url, sizeof(url), "https://api.music.yandex.net/rotor/station/user:onyourwave/tracks");
            }
            NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_wave.json"];
            NSString *waveTsv = [cacheDir stringByAppendingPathComponent:@"ym_wave.tsv"];
            if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
                if (g_ym_wave_gen != my_gen) { [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil]; return; }
                char *js = ym_read_file_all(tmp, NULL);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
                if (js) {
                    FILE *tf = fopen(waveTsv.UTF8String, "wb");
                    if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                    free(js);
                    if (g_ym_wave_gen != my_gen) return;
                    FILE *rf = fopen(waveTsv.UTF8String, "rb");
                    if (rf) {
                        char line[2048];
                        while (fgets(line, sizeof(line), rf)) {
                            char *tab = strchr(line, '\t');
                            if (tab && tab > line) {
                                size_t nl = (size_t)(tab - line);
                                if (nl >= sizeof(g_ym_wave_last)) nl = sizeof(g_ym_wave_last) - 1;
                                memcpy(g_ym_wave_last, line, nl);
                                g_ym_wave_last[nl] = '\0';
                            }
                        }
                        fclose(rf);
                    }
                    if (ym_file_nonempty(waveTsv)) {
                        const char *u = waveTsv.UTF8String;
                        ym_set_buf(g_ym_wave_res, &g_ym_wave_len, sizeof(g_ym_wave_res), u, strlen(u));
                        bl_push_event_ext(64, more ? 2.0 : 0.0);
                        ym_spawn_covers(waveTsv);
                        return;
                    }
                }
            }
            bl_push_event_ext(64, 1.0);
        }
    });
}

void bl_ym_search(const uint8_t *query, uint64_t n) {
    if (!query || n == 0) return;
    NSString *qStr = [[NSString alloc] initWithBytes:query length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!qStr || qStr.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            if (!g_ym_token[0]) { bl_push_event_ext(66, 1.0); return; }
            NSString *cacheDir = ym_cache_dir();
            char enc[1536], url[2048];
            url_encode_utf8(qStr.UTF8String ?: "", enc, sizeof(enc));
            snprintf(url, sizeof(url), "https://api.music.yandex.net/search?type=track&text=%s&page=0", enc);
            NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_search.json"];
            NSString *outTsv = [cacheDir stringByAppendingPathComponent:@"ym_search.tsv"];
            if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
                char *js = ym_read_file_all(tmp, NULL);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
                if (js) {
                    FILE *tf = fopen(outTsv.UTF8String, "wb");
                    if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                    free(js);
                    char res[2048];
                    int rn = snprintf(res, sizeof(res), "%s\n%s", qStr.UTF8String ?: "", outTsv.UTF8String);
                    ym_set_buf(g_ym_search_res, &g_ym_search_len, sizeof(g_ym_search_res), res, (rn > 0) ? (size_t)rn : 0);
                    bl_push_event_ext(66, 0.0);
                    ym_spawn_covers(outTsv);
                    return;
                }
            }
            bl_push_event_ext(66, 1.0);
        }
    });
}

void bl_ym_like(const uint8_t *track_id, uint64_t n, int32_t add) {
    if (!track_id || n == 0) return;
    NSString *tid = [[NSString alloc] initWithBytes:track_id length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!tid || tid.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ym_load_token();
            NSString *cacheDir = ym_cache_dir();
            if (g_ym_token[0] && ym_ensure_account(cacheDir)) {
                char url[512], body[128];
                NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_like.tmp"];
                snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks/%s",
                    g_ym_uid, add ? "add-multiple" : "remove");
                snprintf(body, sizeof(body), "track-ids=%s", tid.UTF8String);
                ym_curl_to_file(url, g_ym_token, body, tmp);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
            }
        }
    });
}

void bl_ym_like_playlist(const uint8_t *owner, uint64_t on, const uint8_t *kind, uint64_t kn, int32_t add) {
    if (!owner || on == 0 || !kind || kn == 0) return;
    NSString *ownerStr = [[NSString alloc] initWithBytes:owner length:(NSUInteger)on encoding:NSUTF8StringEncoding];
    NSString *kindStr = [[NSString alloc] initWithBytes:kind length:(NSUInteger)kn encoding:NSUTF8StringEncoding];
    if (!ownerStr || !kindStr) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            ym_load_token();
            NSString *cacheDir = ym_cache_dir();
            if (g_ym_token[0] && ym_ensure_account(cacheDir)) {
                char url[512], body[128];
                NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_pllike.tmp"];
                snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/playlists/%s",
                    g_ym_uid, add ? "add-multiple" : "remove");
                snprintf(body, sizeof(body), "values=%s:%s", ownerStr.UTF8String, kindStr.UTF8String);
                ym_curl_to_file(url, g_ym_token, body, tmp);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
            }
        }
    });
}

// ---- Cache size & clear

int64_t bl_cache_size(int32_t kind) {
    @autoreleasepool {
        if (kind == 1) return ym_dir_size(ym_offline_dir());
        return ym_dir_size(ym_cache_root());
    }
}

void bl_clear_cache(void) {
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *root = ym_cache_root();
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:root error:nil];
        for (NSString *name in items) {
            [fm removeItemAtPath:[root stringByAppendingPathComponent:name] error:nil];
        }
        (void)ym_cache_dir();
    }
}

void bl_ym_remove_offline(const uint8_t *track_id, uint64_t n) {
    if (!track_id || n == 0) return;
    @autoreleasepool {
        NSString *tid = [[NSString alloc] initWithBytes:track_id length:(NSUInteger)n encoding:NSUTF8StringEncoding];
        if (!tid || tid.length == 0) return;
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = ym_offline_dir();
        NSArray<NSString *> *exts = @[@"flac", @"m4a", @"mp3"];
        for (NSString *ext in exts) {
            NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.%@", tid, ext]];
            if ([fm fileExistsAtPath:path]) {
                [fm removeItemAtPath:path error:nil];
            }
        }
        NSString *cpath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_c_%@.jpg", tid]];
        if ([fm fileExistsAtPath:cpath]) {
            [fm removeItemAtPath:cpath error:nil];
        }
    }
}

uint64_t bl_ym_offline_list(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    @autoreleasepool {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = ym_offline_dir();
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:dir error:nil];
        uint64_t written = 0;
        for (NSString *name in items) {
            if (![name hasPrefix:@"ym_"]) continue;
            NSString *ext = [[name pathExtension] lowercaseString];
            int is_flac = 0;
            if ([ext isEqualToString:@"flac"]) { is_flac = 1; }
            else if (![ext isEqualToString:@"m4a"] && ![ext isEqualToString:@"mp3"]) { continue; }
            NSString *stem = [name stringByDeletingPathExtension];
            if (stem.length <= 3) continue;
            NSString *tid = [stem substringFromIndex:3];
            if (tid.length == 0) continue;
            NSString *full = [dir stringByAppendingPathComponent:name];
            if (!ym_file_nonempty(full)) continue;
            NSString *line = [NSString stringWithFormat:@"%@\tfile:%@\t%d\n", tid, full, is_flac];
            const char *u = line.UTF8String;
            if (!u) continue;
            uint64_t len = (uint64_t)strlen(u);
            if (written + len > cap) break;
            memcpy(out + written, u, (size_t)len);
            written += len;
        }
        if (written > 0) ym_spawn_offline_covers();
        return written;
    }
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
        if (strncasecmp(p, " feat.", 6) == 0 || strncasecmp(p, " feat ", 6) == 0 ||
            strncasecmp(p, " ft.", 4) == 0 || strncasecmp(p, " ft ", 4) == 0 ||
            strncasecmp(p, " x ", 3) == 0) {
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

static bool lrc_curl_fast(const char *url, NSString *tmpPath, char *out_lyr, size_t cap) {
    @try {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
        task.arguments = @[
            @"-fsSL", @"-H", @"User-Agent: bloodPlayer/1.0 (macOS)",
            @"--connect-timeout", @"5", @"--max-time", @"12",
            @"-o", tmpPath, [NSString stringWithUTF8String:url]
        ];
        task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        task.standardError = [NSFileHandle fileHandleWithNullDevice];
        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
        NSError *err = nil;
        if (![task launchAndReturnError:&err]) return false;

        bool found = false;
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        while (task.isRunning) {
            usleep(100000);
            char *buf = ym_read_file_all(tmpPath, NULL);
            if (buf) {
                if (json_str_multiline_all(buf, "syncedLyrics", out_lyr, cap)) {
                    free(buf);
                    found = true;
                    [task terminate];
                    break;
                }
                if ((CFAbsoluteTimeGetCurrent() - t0) >= 1.2 && json_str_multiline_all(buf, "plainLyrics", out_lyr, cap)) {
                    free(buf);
                    found = true;
                    [task terminate];
                    break;
                }
                free(buf);
            }
        }
        [task waitUntilExit];
        if (!found) {
            char *buf = ym_read_file_all(tmpPath, NULL);
            if (buf) {
                if (json_str_multiline_all(buf, "syncedLyrics", out_lyr, cap) ||
                    json_str_multiline_all(buf, "plainLyrics", out_lyr, cap)) {
                    found = true;
                }
                free(buf);
            }
        }
        [[NSFileManager defaultManager] removeItemAtPath:tmpPath error:nil];
        return found;
    } @catch (NSException *ex) {
        (void)ex;
        return false;
    }
}

void bl_fetch_lyrics(const uint8_t *artist, uint64_t an, const uint8_t *title, uint64_t tn) {
    if (!title || tn == 0) return;
    NSString *arStr = (artist && an > 0) ? ([[NSString alloc] initWithBytes:artist length:(NSUInteger)an encoding:NSUTF8StringEncoding] ?: @"") : @"";
    NSString *tiStr = [[NSString alloc] initWithBytes:title length:(NSUInteger)tn encoding:NSUTF8StringEncoding] ?: @"";
    if (tiStr.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            char clean_artist[256], clean_title[256], prim_artist[256];
            strip_title_noise(arStr.UTF8String ?: "", clean_artist, sizeof(clean_artist));
            strip_title_noise(tiStr.UTF8String ?: "", clean_title, sizeof(clean_title));
            split_artist_title(clean_artist, sizeof(clean_artist), clean_title);
            primary_artist_of(clean_artist, prim_artist, sizeof(prim_artist));

            char cache_key[520];
            snprintf(cache_key, sizeof(cache_key), "%s|%s", clean_artist, clean_title);
            uint64_t h = fnv1a_64(cache_key);
            NSString *cachedLrc = [ym_lyrics_cache_dir() stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx.lrc", (unsigned long long)h]];
            if (ym_file_nonempty(cachedLrc)) {
                const char *u = cachedLrc.UTF8String;
                ym_set_buf(g_ym_lrc_res, &g_ym_lrc_len, sizeof(g_ym_lrc_res), u, strlen(u));
                bl_push_event_ext(65, 0.0);
                return;
            }

            char ea[768], ep[768], et[768];
            url_encode_utf8(clean_artist, ea, sizeof(ea));
            url_encode_utf8(prim_artist, ep, sizeof(ep));
            url_encode_utf8(clean_title, et, sizeof(et));

            NSString *tmp = [ym_cache_dir() stringByAppendingPathComponent:@"lyrics.json"];
            char *lyr = (char *)calloc(1, 65536);
            if (!lyr) { bl_push_event_ext(65, 1.0); return; }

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
                FILE *f = fopen(cachedLrc.UTF8String, "wb");
                if (f) { fwrite(lyr, 1, strlen(lyr), f); fclose(f); }
                const char *u = cachedLrc.UTF8String;
                ym_set_buf(g_ym_lrc_res, &g_ym_lrc_len, sizeof(g_ym_lrc_res), u, strlen(u));
                free(lyr);
                bl_push_event_ext(65, 0.0);
                return;
            }
            free(lyr);
            bl_push_event_ext(65, 1.0);
        }
    });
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

void bl_update_check(int32_t manual) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *tmp = [ym_cache_dir() stringByAppendingPathComponent:@"gh_release.json"];
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm removeItemAtPath:tmp error:nil];

            NSTask *task = [[NSTask alloc] init];
            task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
            task.arguments = @[
                @"-fsSL", @"--connect-timeout", @"6", @"--max-time", @"10",
                @"-H", @"Accept: application/vnd.github+json",
                @"-H", @"User-Agent: bloodPlayer/" BLOOD_APP_VERSION,
                @"-o", tmp,
                @"https://api.github.com/repos/" BLOOD_UPDATE_REPO "/releases/latest"
            ];
            task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
            task.standardError = [NSFileHandle fileHandleWithNullDevice];
            NSError *err = nil;
            bool ok = [task launchAndReturnError:&err];
            if (ok) [task waitUntilExit];
            if (!ok || task.terminationStatus != 0) {
                [fm removeItemAtPath:tmp error:nil];
                if (manual) bl_push_event_ext(67, -1.0);
                return;
            }
            NSData *data = [NSData dataWithContentsOfFile:tmp];
            [fm removeItemAtPath:tmp error:nil];
            if (!data || data.length == 0) {
                if (manual) bl_push_event_ext(67, -1.0);
                return;
            }
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (![json isKindOfClass:[NSDictionary class]]) {
                if (manual) bl_push_event_ext(67, -1.0);
                return;
            }
            NSString *tag = [json[@"tag_name"] isKindOfClass:[NSString class]] ? json[@"tag_name"] : @"";
            if (tag.length == 0) {
                if (manual) bl_push_event_ext(67, -1.0);
                return;
            }
            if (semver_cmp(tag.UTF8String, BLOOD_APP_VERSION) <= 0) {
                if (manual) bl_push_event_ext(67, 0.0);
                return;
            }
            NSArray *assets = [json[@"assets"] isKindOfClass:[NSArray class]] ? json[@"assets"] : @[];
            NSString *dlUrl = @"";
            for (NSDictionary *a in assets) {
                if (![a isKindOfClass:[NSDictionary class]]) continue;
                NSString *aname = [a[@"name"] isKindOfClass:[NSString class]] ? [a[@"name"] lowercaseString] : @"";
                NSString *burl = [a[@"browser_download_url"] isKindOfClass:[NSString class]] ? a[@"browser_download_url"] : @"";
                if (burl.length == 0) continue;
                if ([aname hasSuffix:@".dmg"] || ([aname containsString:@"mac"] && [aname hasSuffix:@".zip"])) {
                    dlUrl = burl;
                    break;
                }
            }
            if (dlUrl.length == 0) {
                dlUrl = [json[@"html_url"] isKindOfClass:[NSString class]] ? json[@"html_url"] : @"";
            }
            NSString *verClean = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
            NSString *res = [NSString stringWithFormat:@"%@\t%@", verClean, dlUrl];
            const char *u = res.UTF8String;
            if (u) ym_set_buf(g_ym_upd_res, &g_ym_upd_len, sizeof(g_ym_upd_res), u, strlen(u));
            bl_push_event_ext(67, 1.0);
        }
    });
}

void bl_update_install(const uint8_t *url, uint64_t n) {
    if (!url || n == 0) return;
    NSString *urlStr = [[NSString alloc] initWithBytes:url length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!urlStr || urlStr.length == 0) return;
    // If it's a web page rather than direct asset, open it in the browser
    if (![[urlStr lowercaseString] hasSuffix:@".dmg"] && ![[urlStr lowercaseString] hasSuffix:@".zip"]) {
        NSURL *u = [NSURL URLWithString:urlStr];
        if (u) {
            NSTask *op = [[NSTask alloc] init];
            op.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
            op.arguments = @[urlStr];
            [op launchAndReturnError:nil];
        }
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            BOOL isZip = [[urlStr lowercaseString] hasSuffix:@".zip"];
            NSString *ext = isZip ? @"zip" : @"dmg";
            NSString *dst = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"bloodPlayer_update.%@", ext]];
            [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
            if (!ym_curl_to_file(urlStr.UTF8String, NULL, NULL, dst) || !ym_file_nonempty(dst)) {
                bl_push_event_ext(67, -1.0);
                return;
            }
            NSString *appPath = [[NSBundle mainBundle] bundlePath];
            BOOL isAppBundle = [appPath hasSuffix:@".app"];
            if (!isAppBundle) {
                NSTask *op = [[NSTask alloc] init];
                op.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
                op.arguments = @[dst];
                [op launchAndReturnError:nil];
                return;
            }
            NSString *scriptPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bloodPlayer_updater.sh"];
            int pid = (int)getpid();
            NSString *script;
            if (isZip) {
                script = [NSString stringWithFormat:
                    @"#!/bin/sh\n"
                    "while kill -0 %d 2>/dev/null; do sleep 0.2; done\n"
                    "STAGE=\"$(mktemp -d)\"\n"
                    "unzip -q -o '%@' -d \"$STAGE\" || exit 1\n"
                    "NEW_APP=\"$(find \"$STAGE\" -maxdepth 3 -name '*.app' | head -n 1)\"\n"
                    "if [ -n \"$NEW_APP\" ]; then\n"
                    "  rm -rf '%@'\n"
                    "  cp -R \"$NEW_APP\" '%@'\n"
                    "  xattr -cr '%@' 2>/dev/null || true\n"
                    "  open '%@'\n"
                    "fi\n"
                    "rm -rf \"$STAGE\" '%@' '%@'\n",
                    pid, dst, appPath, appPath, appPath, appPath, dst, scriptPath];
            } else {
                script = [NSString stringWithFormat:
                    @"#!/bin/sh\n"
                    "while kill -0 %d 2>/dev/null; do sleep 0.2; done\n"
                    "MNT=\"$(mktemp -d)\"\n"
                    "hdiutil attach -nobrowse -quiet -mountpoint \"$MNT\" '%@' || { open '%@'; exit 1; }\n"
                    "NEW_APP=\"$(find \"$MNT\" -maxdepth 2 -name '*.app' | head -n 1)\"\n"
                    "if [ -n \"$NEW_APP\" ]; then\n"
                    "  rm -rf '%@'\n"
                    "  cp -R \"$NEW_APP\" '%@'\n"
                    "  xattr -cr '%@' 2>/dev/null || true\n"
                    "  hdiutil detach -quiet \"$MNT\" || true\n"
                    "  open '%@'\n"
                    "else\n"
                    "  hdiutil detach -quiet \"$MNT\" || true\n"
                    "  open '%@'\n"
                    "fi\n"
                    "rm -rf \"$MNT\" '%@' '%@'\n",
                    pid, dst, dst, appPath, appPath, appPath, appPath, dst, dst, scriptPath];
            }
            [script writeToFile:scriptPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            chmod(scriptPath.UTF8String, 0755);
            NSTask *runner = [[NSTask alloc] init];
            runner.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
            runner.arguments = @[@"-c", [NSString stringWithFormat:@"nohup '%@' >/dev/null 2>&1 &", scriptPath]];
            [runner launchAndReturnError:nil];
            exit(0);
        }
    });
}

static void ym_spawn_url_cover(NSString *key, NSString *fname, NSString *url) {
    if (!key.length || !fname.length || ![url hasPrefix:@"https://"]) return;
    NSString *cacheDir = ym_cache_dir();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *dst = [cacheDir stringByAppendingPathComponent:fname];
            bool ok = ym_valid_cached_cover(dst);
            if (!ok) ok = ym_download_cover_url(url, dst);
            if (ok) {
                NSString *msg = [NSString stringWithFormat:@"%@\nfile:%@", key, dst];
                const char *u = msg.UTF8String;
                if (u) bl_push_thumb_ext(u, strlen(u));
            }
        }
    });
}

// Loads Yandex Music artist page (`/artists/<id>/brief-info`): avatar, popularTracks, and albums.
void bl_ym_artist(const uint8_t *uri_raw, uint64_t n) {
    if (!uri_raw || n == 0) return;
    NSString *uriStr = [[NSString alloc] initWithBytes:uri_raw length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!uriStr || ![uriStr hasPrefix:@"ym:artist:"]) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            if (!g_ym_token[0]) { bl_push_event_ext(68, 1.0); return; }
            NSString *cacheDir = ym_cache_dir();
            NSString *tail = [uriStr substringFromIndex:[@"ym:artist:" length]];
            NSString *artistId = @"";
            NSString *artistName = tail;
            NSRange colon = [tail rangeOfString:@":"];
            if (colon.location != NSNotFound) {
                NSString *maybeId = [tail substringToIndex:colon.location];
                NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
                if (maybeId.length > 0 && [maybeId rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
                    artistId = maybeId;
                    artistName = [tail substringFromIndex:colon.location + 1];
                }
            }
            if (artistId.length == 0 && artistName.length > 0) {
                char enc[1024], surl[1536];
                url_encode_utf8(artistName.UTF8String ?: "", enc, sizeof(enc));
                snprintf(surl, sizeof(surl), "https://api.music.yandex.net/search?type=artist&text=%s&page=0", enc);
                NSString *stmp = [cacheDir stringByAppendingPathComponent:@"ym_ar_search.json"];
                if (ym_curl_to_file(surl, g_ym_token, NULL, stmp)) {
                    char *sjs = ym_read_file_all(stmp, NULL);
                    [[NSFileManager defaultManager] removeItemAtPath:stmp error:nil];
                    if (sjs) {
                        const char *arr = strstr(sjs, "\"artists\"");
                        if (arr) {
                            const char *res = strstr(arr, "\"results\"");
                            if (res) {
                                char aid[64];
                                aid[0] = '\0';
                                json_num(res, "id", aid, sizeof(aid));
                                if (aid[0]) artistId = [NSString stringWithUTF8String:aid];
                            }
                        }
                        free(sjs);
                    }
                }
            }
            if (artistId.length == 0) { bl_push_event_ext(68, 1.0); return; }

            char url[512];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/artists/%s/brief-info", artistId.UTF8String);
            NSString *tmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ar_%@.json", artistId]];
            if (!ym_curl_to_file(url, g_ym_token, NULL, tmp)) { bl_push_event_ext(68, 1.0); return; }
            char *js = ym_read_file_all(tmp, NULL);
            [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
            if (!js) { bl_push_event_ext(68, 1.0); return; }

            char aname[256], acov[512], acurl[600], ogcov[512], ogurl[600], adesc[1024], listeners[64];
            aname[0] = acov[0] = acurl[0] = ogcov[0] = ogurl[0] = adesc[0] = listeners[0] = '\0';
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
            NSString *avatarFileUri = @"";
            if (acurl[0]) {
                NSString *avDst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ar_p_%@.jpg", artistId]];
                bool ok = ym_file_nonempty(avDst);
                if (!ok) ok = ym_curl_to_file(acurl, NULL, NULL, avDst);
                if (ok) {
                    avatarFileUri = [NSString stringWithFormat:@"file:%@", avDst];
                    NSString *msg = [NSString stringWithFormat:@"%@\n%@", uriStr, avatarFileUri];
                    const char *u = msg.UTF8String;
                    if (u) bl_push_thumb_ext(u, strlen(u));
                }
            }
            NSString *bannerFileUri = @"";
            if (ogurl[0]) {
                NSString *bgDst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ar_bg_%@.jpg", artistId]];
                bool ok = ym_file_nonempty(bgDst);
                if (!ok) ok = ym_curl_to_file(ogurl, NULL, NULL, bgDst);
                if (ok) bannerFileUri = [NSString stringWithFormat:@"file:%@", bgDst];
            }

            // Write popular tracks TSV (bounded to popularTracks array only)
            NSString *trTsv = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ar_%@_tracks.tsv", artistId]];
            FILE *tf = fopen(trTsv.UTF8String, "wb");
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
                    if (slice) {
                        memcpy(slice, pop_sec, plen);
                        slice[plen] = '\0';
                        write_tracks_tsv(slice, tf);
                        free(slice);
                    }
                }
                fclose(tf);
            }

            // Write albums TSV & download album covers from top-level albums + alsoAlbums
            NSString *alTsv = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_ar_%@_albums.tsv", artistId]];
            FILE *af = fopen(alTsv.UTF8String, "wb");
            if (af) {
                NSMutableSet<NSString *> *seenAl = [NSMutableSet set];
                const char *sections[2] = { alb_sec, also_sec };
                for (int si = 0; si < 2; si++) {
                    const char *sec = sections[si];
                    if (!sec || *sec != '[') continue;
                    const char *p = sec + 1;
                    while (seenAl.count < 36 && p < res_end) {
                        while (p < res_end && (*p == ' ' || *p == '\n' || *p == '\r' || *p == '\t' || *p == ',')) p++;
                        if (p >= res_end || *p == ']') break;
                        if (*p != '{') { p++; continue; }
                        const char *obj_end = find_obj_end(p, res_end);
                        char aid[64], atitle[512], ayear[32], alcov[512], alurl[600];
                        aid[0] = atitle[0] = ayear[0] = alcov[0] = alurl[0] = '\0';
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
                            NSString *aidStr = [NSString stringWithUTF8String:aid];
                            if (![seenAl containsObject:aidStr]) {
                                [seenAl addObject:aidStr];
                                NSString *alFile = [NSString stringWithFormat:@"ym_al_%s.jpg", aid];
                                NSString *alDst = [cacheDir stringByAppendingPathComponent:alFile];
                                NSString *alLocal = ym_file_nonempty(alDst) ? [NSString stringWithFormat:@"file:%@", alDst] : @"";
                                fprintf(af, "%s\t%s\t%s\t%s\t%s\n", aid, atitle, ayear, alurl, alLocal.UTF8String ?: "");
                                if (alurl[0]) {
                                    NSString *alKey = [NSString stringWithFormat:@"ym:album:%s", aid];
                                    ym_spawn_url_cover(alKey, alFile, [NSString stringWithUTF8String:alurl]);
                                }
                            }
                        }
                        p = obj_end;
                    }
                }
                fclose(af);
            }
            free(js);

            NSString *finalName = aname[0] ? [NSString stringWithUTF8String:aname] : artistName;
            NSString *descStr = adesc[0] ? ([NSString stringWithUTF8String:adesc] ?: @"") : @"";
            NSString *resStr = [NSString stringWithFormat:@"%@\n%@\n%@\n%@\n%@\n%@\n%@", uriStr, finalName ?: artistName, avatarFileUri, bannerFileUri, descStr, trTsv, alTsv];
            const char *ru = resStr.UTF8String ?: "";
            ym_set_buf(g_ym_artist_res, &g_ym_artist_len, sizeof(g_ym_artist_res), ru, strlen(ru));
            bl_push_event_ext(68, 0.0);
            ym_spawn_covers(trTsv);
        }
    });
}

// Loads Yandex Music album page (`/albums/<id>/with-tracks`).
void bl_ym_album(const uint8_t *album_id_raw, uint64_t n) {
    if (!album_id_raw || n == 0) return;
    NSString *albumId = [[NSString alloc] initWithBytes:album_id_raw length:(NSUInteger)n encoding:NSUTF8StringEncoding];
    if (!albumId || albumId.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            if (!g_ym_token[0]) { bl_push_event_ext(69, 1.0); return; }
            NSString *cacheDir = ym_cache_dir();
            char url[512];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/albums/%s/with-tracks", albumId.UTF8String);
            NSString *tmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_al_%@.json", albumId]];
            if (!ym_curl_to_file(url, g_ym_token, NULL, tmp)) { bl_push_event_ext(69, 1.0); return; }
            char *js = ym_read_file_all(tmp, NULL);
            [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
            if (!js) { bl_push_event_ext(69, 1.0); return; }

            char title[512], artist[256], year[32], cov[512], curl[600];
            title[0] = artist[0] = year[0] = cov[0] = curl[0] = '\0';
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

            NSString *coverFileUri = @"";
            if (curl[0]) {
                NSString *cDst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_al_%@.jpg", albumId]];
                bool ok = ym_file_nonempty(cDst);
                if (!ok) ok = ym_curl_to_file(curl, NULL, NULL, cDst);
                if (ok) {
                    coverFileUri = [NSString stringWithFormat:@"file:%@", cDst];
                    NSString *msg = [NSString stringWithFormat:@"ym:album:%@\n%@", albumId, coverFileUri];
                    const char *u = msg.UTF8String;
                    if (u) bl_push_thumb_ext(u, strlen(u));
                }
            }

            NSString *trTsv = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_al_%@_tracks.tsv", albumId]];
            FILE *tf = fopen(trTsv.UTF8String, "wb");
            if (tf) {
                write_tracks_tsv(vol ? vol : js, tf);
                fclose(tf);
            }
            free(js);

            NSString *titleStr = [NSString stringWithUTF8String:title] ?: @"";
            NSString *artistStr = [NSString stringWithUTF8String:artist] ?: @"";
            NSString *yearStr = [NSString stringWithUTF8String:year] ?: @"";
            NSString *resStr = [NSString stringWithFormat:@"%@\n%@\n%@\n%@\n%@\n%@", albumId, titleStr, artistStr, yearStr, coverFileUri, trTsv];
            const char *ru = resStr.UTF8String ?: "";
            ym_push_album(ru, strlen(ru));
            bl_push_event_ext(69, 0.0);
            ym_spawn_covers(trTsv);
        }
    });
}
