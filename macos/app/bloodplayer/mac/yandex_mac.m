// Optional Yandex Music API client and LRCLIB lyrics fetcher for macOS.
// Uses native /usr/bin/curl, CommonCrypto (CC_MD5), Foundation, and GCD — zero third-party deps.
// OAuth token is stored only in ~/Library/Application Support/bloodPlayer/ym_token.dat (never in state.json or logs).
#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern void bl_push_event_ext(int32_t what, double value);
extern void bl_push_thumb_ext(const char *msg, size_t len);

// Event codes (kept distinct from macOS menu/nav codes 40..43):
//   61 = YM sync done
//   62 = YM playlist loaded
//   63 = YM track MP3 ready
//   64 = YM My Wave loaded (0.0 fresh, 2.0 append)
//   65 = LRCLIB lyrics loaded

static NSLock *g_ym_lock = nil;
static char g_ym_res[8192];
static size_t g_ym_res_len = 0;
static char g_ym_uid[64];
static char g_ym_user[256];
static char g_ym_token[512];
static char g_ym_wave_last[64];
static bool g_ym_loaded = false;

static NSLock *ym_lock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g_ym_lock = [[NSLock alloc] init]; });
    return g_ym_lock;
}

static void ym_set_res(const char *s, size_t n) {
    [ym_lock() lock];
    size_t c = (n < sizeof(g_ym_res) - 1) ? n : sizeof(g_ym_res) - 1;
    if (c > 0) memcpy(g_ym_res, s, c);
    g_ym_res[c] = '\0';
    g_ym_res_len = c;
    [ym_lock() unlock];
}

uint64_t bl_ym_result(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    [ym_lock() lock];
    uint64_t n = (g_ym_res_len < cap) ? (uint64_t)g_ym_res_len : cap;
    if (n > 0) memcpy(out, g_ym_res, (size_t)n);
    g_ym_res_len = 0;
    [ym_lock() unlock];
    return n;
}

static NSString *ym_support_dir(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Application Support/bloodPlayer"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *ym_cache_dir(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Caches/bloodPlayer/streams"];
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

static void ym_extract_token(const char *raw, size_t len, char *out, size_t cap) {
    out[0] = '\0';
    if (!raw || len == 0 || cap == 0) return;
    char *tmp = (char *)malloc(len + 1);
    if (!tmp) return;
    memcpy(tmp, raw, len);
    tmp[len] = '\0';
    char *s = tmp;
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    size_t sl = strlen(s);
    while (sl > 0 && (s[sl - 1] == ' ' || s[sl - 1] == '\t' || s[sl - 1] == '\r' || s[sl - 1] == '\n')) s[--sl] = '\0';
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

static bool ym_curl_to_file(const char *url, const char *auth_tok, const char *post_body, NSString *dst) {
    if (!url || !url[0] || !dst) return false;
    @try {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
        NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObjects:
            @"-fsSL", @"--connect-timeout", @"10",
            @"--max-time", (auth_tok && auth_tok[0]) ? @"30" : @"45", nil];
        if (auth_tok && auth_tok[0]) {
            [args addObject:@"-H"];
            [args addObject:[NSString stringWithFormat:@"Authorization: OAuth %s", auth_tok]];
            [args addObject:@"-H"];
            [args addObject:@"X-Yandex-Music-Client: YandexMusicAndroid/24023621"];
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

static char *ym_read_file_all(NSString *path, size_t *out_len) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length == 0 || data.length > 16 * 1024 * 1024) return NULL;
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

static void ym_spawn_covers(NSString *tsvPath) {
    NSString *cacheDir = [tsvPath stringByDeletingLastPathComponent];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *raw = [NSString stringWithContentsOfFile:tsvPath encoding:NSUTF8StringEncoding error:nil];
            if (!raw || raw.length == 0) return;
            NSMutableArray<NSArray<NSString *> *> *items = [NSMutableArray array];
            for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
                if (items.count >= 150) break;
                NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                if (t.length == 0) continue;
                NSArray<NSString *> *cols = [t componentsSeparatedByString:@"\t"];
                if (cols.count >= 5 && cols[0].length > 0 && [cols[4] hasPrefix:@"https://"]) {
                    [items addObject:@[cols[0], cols[4]]];
                }
            }
            if (items.count == 0) return;
            dispatch_semaphore_t sem = dispatch_semaphore_create(6);
            for (NSArray<NSString *> *pair in items) {
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    @autoreleasepool {
                        NSString *tid = pair[0];
                        NSString *url = pair[1];
                        NSString *dst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_c_%@.jpg", tid]];
                        bool ok = ym_file_nonempty(dst);
                        if (!ok) ok = ym_curl_to_file(url.UTF8String, NULL, NULL, dst);
                        if (ok) {
                            NSString *msg = [NSString stringWithFormat:@"ym:%@\nfile:%@", tid, dst];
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

static void ym_do_sync(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            ym_load_token();
            if (!g_ym_token[0]) { bl_push_event_ext(61, 1.0); return; }
            NSString *cacheDir = ym_cache_dir();
            if (!ym_ensure_account(cacheDir)) { bl_push_event_ext(61, 1.0); return; }
            NSFileManager *fm = [NSFileManager defaultManager];

            // 1. Playlists list
            char url[512];
            NSString *tmp = [cacheDir stringByAppendingPathComponent:@"ym_pls.json"];
            NSString *plTsv = [cacheDir stringByAppendingPathComponent:@"ym_playlists.tsv"];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/playlists/list", g_ym_uid);
            if (ym_curl_to_file(url, g_ym_token, NULL, tmp)) {
                char *js = ym_read_file_all(tmp, NULL);
                [fm removeItemAtPath:tmp error:nil];
                if (js) {
                    FILE *tf = fopen(plTsv.UTF8String, "wb");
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

            // 2. Liked track IDs -> resolve metadata in batches of 50
            NSString *likedTsv = [cacheDir stringByAppendingPathComponent:@"ym_liked.tsv"];
            NSString *likesTmp = [cacheDir stringByAppendingPathComponent:@"ym_likes.json"];
            snprintf(url, sizeof(url), "https://api.music.yandex.net/users/%s/likes/tracks", g_ym_uid);
            if (ym_curl_to_file(url, g_ym_token, NULL, likesTmp)) {
                char *js = ym_read_file_all(likesTmp, NULL);
                [fm removeItemAtPath:likesTmp error:nil];
                if (js) {
                    FILE *tf = fopen(likedTsv.UTF8String, "wb");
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
                                NSString *ttmp = [cacheDir stringByAppendingPathComponent:@"ym_tr.json"];
                                if (ym_curl_to_file("https://api.music.yandex.net/tracks", g_ym_token, body, ttmp)) {
                                    char *tjs = ym_read_file_all(ttmp, NULL);
                                    [fm removeItemAtPath:ttmp error:nil];
                                    if (tjs) { write_tracks_tsv(tjs, tf); free(tjs); }
                                }
                                count = 0;
                                blen = snprintf(body, sizeof(body), "track-ids=");
                                if (ftell(tf) > 16384) break;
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

            // 3. Chart / new releases for Home shelves
            NSString *newTsv = [cacheDir stringByAppendingPathComponent:@"ym_new.tsv"];
            NSString *chartTmp = [cacheDir stringByAppendingPathComponent:@"ym_chart.json"];
            if (ym_curl_to_file("https://api.music.yandex.net/landing3/chart", g_ym_token, NULL, chartTmp)) {
                char *js = ym_read_file_all(chartTmp, NULL);
                [fm removeItemAtPath:chartTmp error:nil];
                if (js) {
                    FILE *tf = fopen(newTsv.UTF8String, "wb");
                    if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                    free(js);
                }
            }

            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\n%s", g_ym_user[0] ? g_ym_user : g_ym_uid, cacheDir.UTF8String);
            ym_set_res(res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(61, 0.0);
            ym_spawn_covers(likedTsv);
            ym_spawn_covers(newTsv);
        }
    });
}

int32_t bl_ym_has_token(void) {
    ym_load_token();
    return g_ym_token[0] ? 1 : 0;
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
            if (!g_ym_token[0] || !ym_ensure_account(cacheDir)) {
                bl_push_event_ext(62, 1.0);
                return;
            }
            NSString *tmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_pl_%@.json", kindStr]];
            NSString *outTsv = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_pl_%@.tsv", kindStr]];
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
                    ym_set_res(res, (rn > 0) ? (size_t)rn : 0);
                    bl_push_event_ext(62, 0.0);
                    ym_spawn_covers(outTsv);
                    return;
                }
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
            NSString *cacheDir = ym_cache_dir();
            if (!g_ym_token[0]) { bl_push_event_ext(63, 1.0); return; }
            NSFileManager *fm = [NSFileManager defaultManager];
            NSString *mp3Path = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_%@.mp3", tid]];
            if (!ym_file_nonempty(mp3Path)) {
                char url[512];
                NSString *diPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_di_%@.json", tid]];
                snprintf(url, sizeof(url), "https://api.music.yandex.net/tracks/%s/download-info", tid.UTF8String);
                if (!ym_curl_to_file(url, g_ym_token, NULL, diPath)) {
                    bl_push_event_ext(63, 1.0);
                    return;
                }
                char *di = ym_read_file_all(diPath, NULL);
                [fm removeItemAtPath:diPath error:nil];
                if (!di) { bl_push_event_ext(63, 1.0); return; }

                char *info_url = (char *)calloc(1, 4096);
                char *u = (char *)calloc(1, 4096);
                if (!info_url || !u) {
                    free(info_url); free(u); free(di);
                    bl_push_event_ext(63, 1.0);
                    return;
                }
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
                if (!info_url[0]) {
                    free(info_url);
                    bl_push_event_ext(63, 1.0);
                    return;
                }

                NSString *xmlPath = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"ym_xml_%@.xml", tid]];
                bool got_xml = ym_curl_to_file(info_url, NULL, NULL, xmlPath);
                free(info_url);
                if (!got_xml) { bl_push_event_ext(63, 1.0); return; }
                char *xml = ym_read_file_all(xmlPath, NULL);
                [fm removeItemAtPath:xmlPath error:nil];
                if (!xml) { bl_push_event_ext(63, 1.0); return; }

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
                    bl_push_event_ext(63, 1.0);
                    return;
                }
                snprintf(sign_in, 4096, "XGRlBW9FXlekgbPrRHuSiA%s%s", (path[0] == '/') ? path + 1 : path, s);
                char sig[33];
                md5_hex(sign_in, strlen(sign_in), sig);
                snprintf(mp3_url, 4096, "https://%s/get-mp3/%s/%s%s", host, sig, ts, path);
                bool got_mp3 = ym_curl_to_file(mp3_url, NULL, NULL, mp3Path);
                free(path); free(sign_in); free(mp3_url);
                if (!got_mp3) {
                    [fm removeItemAtPath:mp3Path error:nil];
                    bl_push_event_ext(63, 1.0);
                    return;
                }
            }
            char res[2048];
            int rn = snprintf(res, sizeof(res), "%s\nfile:%s", tid.UTF8String, mp3Path.UTF8String);
            ym_set_res(res, (rn > 0) ? (size_t)rn : 0);
            bl_push_event_ext(63, 0.0);
        }
    });
}

void bl_ym_wave(int32_t more) {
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
                char *js = ym_read_file_all(tmp, NULL);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
                if (js) {
                    FILE *tf = fopen(waveTsv.UTF8String, "wb");
                    if (tf) { write_tracks_tsv(js, tf); fclose(tf); }
                    free(js);
                    FILE *rf = fopen(waveTsv.UTF8String, "rb");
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
                    if (ym_file_nonempty(waveTsv)) {
                        const char *u = waveTsv.UTF8String;
                        ym_set_res(u, strlen(u));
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

// ---- LRCLIB lyrics fetcher (syncedLyrics preferred, plainLyrics fallback)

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

static bool json_str_multiline(const char *from, const char *key, char *out, size_t cap) {
    out[0] = '\0';
    char pat[128];
    snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(from, pat);
    if (!p) return false;
    p += strlen(pat);
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != ':') return false;
    p++;
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p != '"') return false;
    p++;
    size_t o = 0;
    while (*p && *p != '"' && o < cap - 1) {
        if (*p == '\\' && p[1]) {
            p++;
            if (*p == 'n') out[o++] = '\n';
            else if (*p == 'r') { /* skip */ }
            else if (*p == 't') out[o++] = '\t';
            else out[o++] = *p;
            p++;
        } else {
            out[o++] = *p++;
        }
    }
    out[o] = '\0';
    return o > 0;
}

void bl_fetch_lyrics(const uint8_t *artist, uint64_t an, const uint8_t *title, uint64_t tn) {
    if (!title || tn == 0) return;
    NSString *arStr = (artist && an > 0) ? ([[NSString alloc] initWithBytes:artist length:(NSUInteger)an encoding:NSUTF8StringEncoding] ?: @"") : @"";
    NSString *tiStr = [[NSString alloc] initWithBytes:title length:(NSUInteger)tn encoding:NSUTF8StringEncoding] ?: @"";
    if (tiStr.length == 0) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *cacheDir = ym_cache_dir();
            char ea[768], et[768], url[2048];
            url_encode_utf8(arStr.UTF8String ?: "", ea, sizeof(ea));
            url_encode_utf8(tiStr.UTF8String ?: "", et, sizeof(et));
            snprintf(url, sizeof(url), "https://lrclib.net/api/get?artist_name=%s&track_name=%s", ea, et);

            NSString *tmp = [cacheDir stringByAppendingPathComponent:@"lyrics.json"];
            NSString *outTxt = [cacheDir stringByAppendingPathComponent:@"lyrics.txt"];
            bool got = ym_curl_to_file(url, NULL, NULL, tmp);
            if (!got) {
                snprintf(url, sizeof(url), "https://lrclib.net/api/search?track_name=%s&artist_name=%s", et, ea);
                got = ym_curl_to_file(url, NULL, NULL, tmp);
            }
            if (got) {
                char *js = ym_read_file_all(tmp, NULL);
                [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];
                if (js) {
                    char *lyr = (char *)calloc(1, 65536);
                    if (lyr) {
                        bool ok = json_str_multiline(js, "syncedLyrics", lyr, 65536);
                        if (!ok) ok = json_str_multiline(js, "plainLyrics", lyr, 65536);
                        if (ok && lyr[0]) {
                            FILE *f = fopen(outTxt.UTF8String, "wb");
                            if (f) { fwrite(lyr, 1, strlen(lyr), f); fclose(f); }
                            const char *u = outTxt.UTF8String;
                            ym_set_res(u, strlen(u));
                            free(lyr); free(js);
                            bl_push_event_ext(65, 0.0);
                            return;
                        }
                        free(lyr);
                    }
                    free(js);
                }
            }
            bl_push_event_ext(65, 1.0);
        }
    });
}
