// Windows 11 native desktop glue for bloodPlayer.
// Handles folder picker (IFileOpenDialog), global media keys, clipboard,
// Explorer reveal, dark titlebar (DWM), fullscreen, window drag, memory/CPU metrics, and wake.
#define COBJMACROS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <dwmapi.h>
#include <psapi.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWCP_ROUND
#define DWMWCP_ROUND 2
#endif

// Event queue from Win32 background hooks (media keys, folder picker) -> UI thread
#define EV_CAP 512
typedef struct BlEvent {
    int32_t what;
    double value;
} BlEvent;

static SRWLOCK g_lock = SRWLOCK_INIT;
static BlEvent g_queue[EV_CAP];
static uint32_t g_qhead = 0, g_qtail = 0;
static char g_picked_path[4096];
static size_t g_picked_len = 0;
#define THUMB_Q_CAP 4096
static char g_thumb_q[THUMB_Q_CAP][1024];
static int g_thumb_head = 0, g_thumb_tail = 0;
static bool g_thumb_notified = false;
#define PRE_Q_CAP 32
static char g_pre_q[PRE_Q_CAP][1536];
static int g_pre_head = 0, g_pre_tail = 0;
static _Atomic uint32_t g_pl_gen = 0;
static _Atomic uint32_t g_fetch_gen = 0;
static _Atomic uint32_t g_pre_seq = 0;

static void push_event(int32_t what, double value);

static void push_pre(const char *msg, size_t len) {
    AcquireSRWLockExclusive(&g_lock);
    int next = (g_pre_tail + 1) % PRE_Q_CAP;
    if (next != g_pre_head) {
        size_t n = (len < sizeof(g_pre_q[0]) - 1) ? len : sizeof(g_pre_q[0]) - 1;
        memcpy(g_pre_q[g_pre_tail], msg, n);
        g_pre_q[g_pre_tail][n] = '\0';
        g_pre_tail = next;
    }
    ReleaseSRWLockExclusive(&g_lock);
    push_event(46, 0.0);
}

uint64_t bl_prefetched(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    uint64_t n = 0;
    AcquireSRWLockExclusive(&g_lock);
    if (g_pre_head != g_pre_tail) {
        const char *s = g_pre_q[g_pre_head];
        size_t len = strlen(s);
        n = (len < cap) ? len : cap;
        memcpy(out, s, (size_t)n);
        g_pre_head = (g_pre_head + 1) % PRE_Q_CAP;
    }
    ReleaseSRWLockExclusive(&g_lock);
    return n;
}

static void push_thumb(const char *msg, size_t len) {
    bool need_ev = false;
    AcquireSRWLockExclusive(&g_lock);
    int next = (g_thumb_tail + 1) % THUMB_Q_CAP;
    if (next != g_thumb_head) {
        size_t n = (len < sizeof(g_thumb_q[0]) - 1) ? len : sizeof(g_thumb_q[0]) - 1;
        memcpy(g_thumb_q[g_thumb_tail], msg, n);
        g_thumb_q[g_thumb_tail][n] = '\0';
        g_thumb_tail = next;
    }
    if (!g_thumb_notified) {
        g_thumb_notified = true;
        need_ev = true;
    }
    ReleaseSRWLockExclusive(&g_lock);
    if (need_ev) push_event(45, 0.0);
}

void bl_push_thumb_ext(const char *msg, size_t len) {
    push_thumb(msg, len);
}

uint64_t bl_thumb(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    uint64_t n = 0;
    AcquireSRWLockExclusive(&g_lock);
    if (g_thumb_head != g_thumb_tail) {
        const char *s = g_thumb_q[g_thumb_head];
        size_t len = strlen(s);
        n = (len < cap) ? len : cap;
        memcpy(out, s, (size_t)n);
        g_thumb_head = (g_thumb_head + 1) % THUMB_Q_CAP;
    } else {
        g_thumb_notified = false;
    }
    ReleaseSRWLockExclusive(&g_lock);
    return n;
}

static _Atomic uint64_t g_host = 0;
static _Atomic bool g_pending = false;
static _Atomic bool g_visible = true;
static HWND g_hwnd = NULL;
static bool g_fullscreen = false;
static WNDPROC g_orig_wndproc = NULL;
static WINDOWPLACEMENT g_prev_wp = { sizeof(WINDOWPLACEMENT), 0, 0, {0, 0}, {0, 0}, {0, 0, 0, 0} };
static LONG_PTR g_prev_style = 0;
static HANDLE g_media_thread = NULL;
static DWORD g_media_tid = 0;
static _Atomic bool g_folder_busy = false;
static HICON g_icon = NULL;

static void find_our_hwnd(void);
#define WM_APP_WAKE (WM_APP + 1u)

static LRESULT CALLBACK blood_frameless_wndproc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_NCCALCSIZE && wp && !g_fullscreen) {
        if (IsZoomed(hwnd)) {
            NCCALCSIZE_PARAMS *ncp = (NCCALCSIZE_PARAMS *)lp;
            MONITORINFO mi;
            mi.cbSize = sizeof(mi);
            if (GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mi)) {
                ncp->rgrc[0] = mi.rcWork;
            }
        }
        return 0;
    }
    return g_orig_wndproc ? CallWindowProcW(g_orig_wndproc, hwnd, msg, wp, lp) : DefWindowProcW(hwnd, msg, wp, lp);
}

static void wake_ui(void) {
    if (!g_hwnd || !IsWindow(g_hwnd)) find_our_hwnd();
    if (g_hwnd && !atomic_exchange_explicit(&g_pending, true, memory_order_acq_rel)) {
        PostMessageW(g_hwnd, WM_APP_WAKE, 0, 0);
    }
}

static void push_event(int32_t what, double value) {
    AcquireSRWLockExclusive(&g_lock);
    uint32_t next = (g_qhead + 1u) % EV_CAP;
    if (next != g_qtail) {
        g_queue[g_qhead].what = what;
        g_queue[g_qhead].value = value;
        g_qhead = next;
    }
    ReleaseSRWLockExclusive(&g_lock);
    wake_ui();
}

void bl_push_event_ext(int32_t what, double value) {
    push_event(what, value);
}

static wchar_t *utf8_to_wide(const uint8_t *s, uint64_t n) {
    int need = MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)n, NULL, 0);
    if (need <= 0) return NULL;
    wchar_t *w = (wchar_t *)malloc(((size_t)need + 1u) * sizeof(wchar_t));
    if (!w) return NULL;
    MultiByteToWideChar(CP_UTF8, 0, (const char *)s, (int)n, w, need);
    w[need] = L'\0';
    return w;
}

static void find_our_hwnd(void) {
    if (g_hwnd && IsWindow(g_hwnd)) return;
    DWORD pid = GetCurrentProcessId();
    HWND h = FindWindowExW(NULL, NULL, L"BloodUiWindowClass", NULL);
    while (h) {
        DWORD wpid = 0;
        GetWindowThreadProcessId(h, &wpid);
        if (wpid == pid) {
            g_hwnd = h;
            return;
        }
        h = FindWindowExW(NULL, h, L"BloodUiWindowClass", NULL);
    }
}

static HICON make_drop_icon(void) {
    const int S = 32;
    BITMAPV5HEADER bi;
    memset(&bi, 0, sizeof(bi));
    bi.bV5Size = sizeof(bi);
    bi.bV5Width = S;
    bi.bV5Height = -S; // top-down
    bi.bV5Planes = 1;
    bi.bV5BitCount = 32;
    bi.bV5Compression = BI_BITFIELDS;
    bi.bV5RedMask   = 0x00FF0000u;
    bi.bV5GreenMask = 0x0000FF00u;
    bi.bV5BlueMask  = 0x000000FFu;
    bi.bV5AlphaMask = 0xFF000000u;

    uint32_t *bits = NULL;
    HDC hdc = GetDC(NULL);
    HBITMAP hColor = CreateDIBSection(hdc, (BITMAPINFO *)&bi, DIB_RGB_COLORS, (void **)&bits, NULL, 0);
    ReleaseDC(NULL, hdc);
    if (!hColor || !bits) return NULL;

    // Draw sleek obsidian rounded square with crimson drop
    for (int y = 0; y < S; y++) {
        for (int x = 0; x < S; x++) {
            float fx = (x + 0.5f) / S * 2.0f - 1.0f;
            float fy = (y + 0.5f) / S * 2.0f - 1.0f;
            // Rounded square SDF
            float ax = fabsf(fx) - 0.62f;
            float ay = fabsf(fy) - 0.62f;
            float sq = sqrtf(fmaxf(ax, 0.0f) * fmaxf(ax, 0.0f) + fmaxf(ay, 0.0f) * fmaxf(ay, 0.0f)) + fminf(fmaxf(ax, ay), 0.0f) - 0.30f;
            if (sq > 0.04f) { bits[y * S + x] = 0; continue; }
            float bg_a = 1.0f - fminf(fmaxf((sq + 0.02f) / 0.06f, 0.0f), 1.0f);
            float r = 16.0f, g = 10.0f, b = 12.0f;
            // Teardrop SDF
            float dx = fx;
            float dy = fy - 0.16f;
            float dr = sqrtf(dx * dx + dy * dy);
            float drop_shape = (dy < 0.0f) ? (fabsf(dx) - (0.44f + dy * 0.66f)) : (dr - 0.44f);
            if (drop_shape < 0.03f && fy > -0.68f) {
                float da = 1.0f - fminf(fmaxf((drop_shape + 0.02f) / 0.05f, 0.0f), 1.0f);
                float t = fminf(fmaxf((fy + 0.68f) / 1.28f, 0.0f), 1.0f);
                float rr = 255.0f * (1.0f - t) + 150.0f * t;
                float gg = 52.0f * (1.0f - t) + 10.0f * t;
                float bb = 78.0f * (1.0f - t) + 30.0f * t;
                r = r * (1.0f - da) + rr * da;
                g = g * (1.0f - da) + gg * da;
                b = b * (1.0f - da) + bb * da;
            }
            uint32_t A = (uint32_t)(bg_a * 255.0f);
            uint32_t R = (uint32_t)r, G = (uint32_t)g, B = (uint32_t)b;
            bits[y * S + x] = (A << 24) | (R << 16) | (G << 8) | B;
        }
    }

    HBITMAP hMask = CreateBitmap(S, S, 1, 1, NULL);
    ICONINFO ii;
    memset(&ii, 0, sizeof(ii));
    ii.fIcon = TRUE;
    ii.hbmMask = hMask;
    ii.hbmColor = hColor;
    HICON icon = CreateIconIndirect(&ii);
    DeleteObject(hMask);
    DeleteObject(hColor);
    return icon;
}

static DWORD WINAPI media_key_thread(LPVOID param) {
    (void)param;
    RegisterHotKey(NULL, 1, MOD_NOREPEAT, VK_MEDIA_PLAY_PAUSE);
    RegisterHotKey(NULL, 2, MOD_NOREPEAT, VK_MEDIA_NEXT_TRACK);
    RegisterHotKey(NULL, 3, MOD_NOREPEAT, VK_MEDIA_PREV_TRACK);
    RegisterHotKey(NULL, 4, MOD_NOREPEAT, VK_MEDIA_STOP);

    MSG msg;
    while (GetMessageW(&msg, NULL, 0, 0) > 0) {
        if (msg.message == WM_HOTKEY) {
            switch (msg.wParam) {
                case 1: push_event(1, 0.0); break; // Toggle
                case 2: push_event(2, 0.0); break; // Next
                case 3: push_event(3, 0.0); break; // Previous
                case 4: push_event(5, 0.0); break; // Pause
                default: break;
            }
        }
    }
    UnregisterHotKey(NULL, 1);
    UnregisterHotKey(NULL, 2);
    UnregisterHotKey(NULL, 3);
    UnregisterHotKey(NULL, 4);
    return 0;
}

static DWORD WINAPI folder_picker_thread(LPVOID param) {
    (void)param;
    CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    IFileOpenDialog *dlg = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_FileOpenDialog, NULL, CLSCTX_INPROC_SERVER, &IID_IFileOpenDialog, (void **)&dlg);
    if (SUCCEEDED(hr) && dlg) {
        DWORD opts = 0;
        IFileOpenDialog_GetOptions(dlg, &opts);
        IFileOpenDialog_SetOptions(dlg, opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
        IFileOpenDialog_SetTitle(dlg, L"Выберите папку с музыкой");
        find_our_hwnd();
        hr = IFileOpenDialog_Show(dlg, g_hwnd);
        if (SUCCEEDED(hr)) {
            IShellItem *item = NULL;
            if (SUCCEEDED(IFileOpenDialog_GetResult(dlg, &item)) && item) {
                PWSTR path = NULL;
                if (SUCCEEDED(IShellItem_GetDisplayName(item, SIGDN_FILESYSPATH, &path)) && path) {
                    AcquireSRWLockExclusive(&g_lock);
                    int n = WideCharToMultiByte(CP_UTF8, 0, path, -1, g_picked_path, (int)sizeof(g_picked_path) - 1, NULL, NULL);
                    g_picked_len = (n > 1) ? (size_t)(n - 1) : 0;
                    ReleaseSRWLockExclusive(&g_lock);
                    CoTaskMemFree(path);
                    if (g_picked_len > 0) push_event(40, 0.0); // Folder picked (matches main.blood)
                }
                IShellItem_Release(item);
            }
        }
        IFileOpenDialog_Release(dlg);
    }
    CoUninitialize();
    atomic_store_explicit(&g_folder_busy, false, memory_order_release);
    return 0;
}

// ---------- Exported C ABI (bl_*) ----------

void bl_wake(void) {
    wake_ui();
}

void bl_awake(void) {
    atomic_store_explicit(&g_pending, false, memory_order_release);
}

void bl_host(uint64_t host) {
    atomic_store_explicit(&g_host, host, memory_order_release);
}

int32_t bl_visible(void) {
    find_our_hwnd();
    if (g_hwnd && IsIconic(g_hwnd)) return 0;
    return atomic_load_explicit(&g_visible, memory_order_relaxed) ? 1 : 0;
}

int32_t bl_setup(uint64_t host) {
    atomic_store_explicit(&g_host, host, memory_order_release);
    find_our_hwnd();
    if (g_hwnd) {
        BOOL dark = TRUE;
        DwmSetWindowAttribute(g_hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
        int pref = DWMWCP_ROUND;
        DwmSetWindowAttribute(g_hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &pref, sizeof(pref));
        // Apply embedded EXE icon (ID 1) to window taskbar & Alt+Tab
        HINSTANCE hinst = GetModuleHandleW(NULL);
        HICON hbig = (HICON)LoadImageW(hinst, MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXICON), GetSystemMetrics(SM_CYICON), LR_DEFAULTCOLOR);
        HICON hsm = (HICON)LoadImageW(hinst, MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR);
        if (hbig) SendMessageW(g_hwnd, WM_SETICON, ICON_BIG, (LPARAM)hbig);
        if (hsm) SendMessageW(g_hwnd, WM_SETICON, ICON_SMALL, (LPARAM)hsm);
        if (!g_orig_wndproc) {
            g_orig_wndproc = (WNDPROC)SetWindowLongPtrW(g_hwnd, GWLP_WNDPROC, (LONG_PTR)blood_frameless_wndproc);
        }
        RECT r;
        GetWindowRect(g_hwnd, &r);
        LONG_PTR style = GetWindowLongPtrW(g_hwnd, GWL_STYLE);
        SetWindowLongPtrW(g_hwnd, GWL_STYLE, style & ~WS_CAPTION);
        SetWindowPos(g_hwnd, NULL, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        if (!g_icon) g_icon = make_drop_icon();
        if (g_icon) {
            SendMessageW(g_hwnd, WM_SETICON, ICON_SMALL, (LPARAM)g_icon);
            SendMessageW(g_hwnd, WM_SETICON, ICON_BIG, (LPARAM)g_icon);
        }
    }
    if (!g_media_thread) {
        g_media_thread = CreateThread(NULL, 0, media_key_thread, NULL, 0, &g_media_tid);
    }
    return 1;
}

void bl_size(double *w, double *h) {
    find_our_hwnd();
    if (g_hwnd) {
        RECT r;
        if (GetClientRect(g_hwnd, &r)) {
            UINT dpi = GetDpiForWindow(g_hwnd);
            double s = (dpi > 0) ? ((double)dpi / 96.0) : 1.0;
            if (w) *w = (double)(r.right - r.left) / s;
            if (h) *h = (double)(r.bottom - r.top) / s;
            return;
        }
    }
    if (w) *w = 1280.0;
    if (h) *h = 820.0;
}

void bl_drag(int32_t twice) {
    find_our_hwnd();
    if (!g_hwnd) return;
    if (twice) {
        ShowWindow(g_hwnd, IsZoomed(g_hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    } else {
        ReleaseCapture();
        SendMessageW(g_hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    }
}

void bl_fullscreen(void) {
    find_our_hwnd();
    if (!g_hwnd) return;
    LONG_PTR style = GetWindowLongPtrW(g_hwnd, GWL_STYLE);
    if (!g_fullscreen) {
        g_prev_style = style;
        g_prev_wp.length = sizeof(WINDOWPLACEMENT);
        GetWindowPlacement(g_hwnd, &g_prev_wp);
        MONITORINFO mi;
        mi.cbSize = sizeof(mi);
        if (GetMonitorInfoW(MonitorFromWindow(g_hwnd, MONITOR_DEFAULTTOPRIMARY), &mi)) {
            SetWindowLongPtrW(g_hwnd, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
            SetWindowPos(
                g_hwnd, HWND_TOP,
                mi.rcMonitor.left, mi.rcMonitor.top,
                mi.rcMonitor.right - mi.rcMonitor.left,
                mi.rcMonitor.bottom - mi.rcMonitor.top,
                SWP_NOOWNERZORDER | SWP_FRAMECHANGED
            );
            g_fullscreen = true;
        }
    } else {
        LONG_PTR restore = (g_prev_style ? g_prev_style : (style | WS_OVERLAPPEDWINDOW)) & ~WS_CAPTION;
        SetWindowLongPtrW(g_hwnd, GWL_STYLE, restore);
        SetWindowPlacement(g_hwnd, &g_prev_wp);
        SetWindowPos(g_hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
        g_fullscreen = false;
    }
}

void bl_minimize(void) {
    find_our_hwnd();
    if (g_hwnd) ShowWindow(g_hwnd, SW_MINIMIZE);
}

void bl_maximize(void) {
    find_our_hwnd();
    if (g_hwnd) ShowWindow(g_hwnd, IsZoomed(g_hwnd) ? SW_RESTORE : SW_MAXIMIZE);
}

void bl_hide_pointer(void) { SetCursor(NULL); }

void bl_copy(const uint8_t *s, uint64_t n) {
    if (!s) return;
    wchar_t *w = utf8_to_wide(s, n);
    if (!w) return;
    size_t bytes = (wcslen(w) + 1u) * sizeof(wchar_t);
    if (OpenClipboard(g_hwnd)) {
        EmptyClipboard();
        HGLOBAL hg = GlobalAlloc(GMEM_MOVEABLE, bytes);
        if (hg) {
            void *p = GlobalLock(hg);
            if (p) {
                memcpy(p, w, bytes);
                GlobalUnlock(hg);
                SetClipboardData(CF_UNICODETEXT, hg);
            } else {
                GlobalFree(hg);
            }
        }
        CloseClipboard();
    }
    free(w);
}

uint64_t bl_paste(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    uint64_t written = 0;
    if (!OpenClipboard(g_hwnd)) return 0;
    HANDLE h = GetClipboardData(CF_UNICODETEXT);
    if (h) {
        const wchar_t *w = (const wchar_t *)GlobalLock(h);
        if (w) {
            int need = WideCharToMultiByte(CP_UTF8, 0, w, -1, NULL, 0, NULL, NULL);
            if (need > 1) {
                int got = WideCharToMultiByte(CP_UTF8, 0, w, -1, (char *)out, (int)cap, NULL, NULL);
                if (got > 1) {
                    written = (uint64_t)(got - 1);
                } else if (got == 0 && GetLastError() == ERROR_INSUFFICIENT_BUFFER) {
                    char *tmp = (char *)malloc((size_t)need);
                    if (tmp) {
                        int g2 = WideCharToMultiByte(CP_UTF8, 0, w, -1, tmp, need, NULL, NULL);
                        if (g2 > 1) {
                            size_t c = ((size_t)(g2 - 1) < (size_t)cap) ? (size_t)(g2 - 1) : (size_t)cap;
                            memcpy(out, tmp, c);
                            written = (uint64_t)c;
                        }
                        free(tmp);
                    }
                }
            }
            GlobalUnlock(h);
        }
    }
    CloseClipboard();
    return written;
}

int32_t bl_still(void) {
    BOOL anim = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &anim, 0);
    return anim ? 0 : 1;
}

void bl_details(const uint8_t *why, uint64_t n) { bl_copy(why, n); }

void bl_reveal(const uint8_t *s, uint64_t n) {
    if (!s || n == 0) return;
    wchar_t *w = utf8_to_wide(s, n);
    if (!w) return;
    size_t cmd_len = wcslen(w) + 32u;
    wchar_t *arg = (wchar_t *)malloc(cmd_len * sizeof(wchar_t));
    if (arg) {
        swprintf(arg, cmd_len, L"/select,\"%s\"", w);
        ShellExecuteW(NULL, L"open", L"explorer.exe", arg, NULL, SW_SHOWNORMAL);
        free(arg);
    }
    free(w);
}

void bl_browse(const uint8_t *s, uint64_t n) {
    if (!s || n == 0) return;
    wchar_t *w = utf8_to_wide(s, n);
    if (!w) return;
    ShellExecuteW(NULL, L"open", w, NULL, NULL, SW_SHOWNORMAL);
    free(w);
}

void bl_folder(void) {
    if (atomic_exchange_explicit(&g_folder_busy, true, memory_order_acq_rel)) return;
    HANDLE th = CreateThread(NULL, 0, folder_picker_thread, NULL, 0, NULL);
    if (th) CloseHandle(th);
    else atomic_store_explicit(&g_folder_busy, false, memory_order_release);
}

typedef struct YtJob {
    wchar_t *url;
    wchar_t *dir;
    bool save;
    char dir_utf8[4096];
} YtJob;

static bool get_app_bin_dir(wchar_t *out, size_t cap) {
    wchar_t base[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"APPDATA", base, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bloodPlayer\\bin", base);
        return true;
    }
    n = GetEnvironmentVariableW(L"USERPROFILE", base, MAX_PATH);
    if (n > 0 && n < MAX_PATH) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\AppData\\Roaming\\bloodPlayer\\bin", base);
        return true;
    }
    return false;
}

static bool find_tool(const wchar_t *exe, const wchar_t *winget_prefix, const wchar_t *sub_rel, wchar_t *out, size_t cap) {
    wchar_t bin[MAX_PATH];
    if (get_app_bin_dir(bin, MAX_PATH)) {
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\%s", bin, exe);
        if (GetFileAttributesW(out) != INVALID_FILE_ATTRIBUTES) return true;
    }
    wchar_t exe_dir[MAX_PATH];
    DWORD en = GetModuleFileNameW(NULL, exe_dir, MAX_PATH);
    if (en > 0 && en < MAX_PATH) {
        for (int i = (int)en - 1; i >= 0; i--) {
            if (exe_dir[i] == L'\\' || exe_dir[i] == L'/') { exe_dir[i] = L'\0'; break; }
        }
        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\bin\\%s", exe_dir, exe);
        if (GetFileAttributesW(out) != INVALID_FILE_ATTRIBUTES) return true;
    }
    if (SearchPathW(NULL, exe, NULL, (DWORD)cap, out, NULL) > 0) return true;
    wchar_t local[MAX_PATH];
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return false;
    _snwprintf_s(out, cap, _TRUNCATE, L"%s\\Microsoft\\WinGet\\Links\\%s", local, exe);
    if (GetFileAttributesW(out) != INVALID_FILE_ATTRIBUTES) return true;
    // Search WinGet Packages folder
    wchar_t pat[MAX_PATH];
    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\Microsoft\\WinGet\\Packages\\%s*", local, winget_prefix);
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW(pat, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
            if (sub_rel && sub_rel[0]) {
                wchar_t inner[MAX_PATH];
                _snwprintf_s(inner, MAX_PATH, _TRUNCATE, L"%s\\Microsoft\\WinGet\\Packages\\%s\\%s*", local, fd.cFileName, sub_rel);
                WIN32_FIND_DATAW fd2;
                HANDLE h2 = FindFirstFileW(inner, &fd2);
                if (h2 != INVALID_HANDLE_VALUE) {
                    do {
                        if (!(fd2.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
                        _snwprintf_s(out, cap, _TRUNCATE, L"%s\\Microsoft\\WinGet\\Packages\\%s\\%s\\bin\\%s", local, fd.cFileName, fd2.cFileName, exe);
                        if (GetFileAttributesW(out) != INVALID_FILE_ATTRIBUTES) {
                            FindClose(h2);
                            FindClose(h);
                            return true;
                        }
                    } while (FindNextFileW(h2, &fd2));
                    FindClose(h2);
                }
            }
            _snwprintf_s(out, cap, _TRUNCATE, L"%s\\Microsoft\\WinGet\\Packages\\%s\\%s", local, fd.cFileName, exe);
            if (GetFileAttributesW(out) != INVALID_FILE_ATTRIBUTES) {
                FindClose(h);
                return true;
            }
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    out[0] = L'\0';
    return false;
}

typedef struct PlThumbJob {
    wchar_t tsv_path[MAX_PATH];
    wchar_t cache_dir[MAX_PATH];
    uint32_t gen;
} PlThumbJob;

static DWORD run_hidden(wchar_t *cmd, DWORD *out_err);

typedef struct PlThumbItem {
    char entry_url[512];
    char thumb_url[512];
} PlThumbItem;

typedef struct PlThumbBatch {
    PlThumbItem items[200];
    int count;
    _Atomic int next;
    wchar_t cache_dir[MAX_PATH];
    wchar_t sysdir[MAX_PATH];
    uint32_t gen;
} PlThumbBatch;

static DWORD WINAPI pl_thumb_worker(LPVOID param) {
    PlThumbBatch *b = (PlThumbBatch *)param;
    for (;;) {
        if (atomic_load_explicit(&g_pl_gen, memory_order_acquire) != b->gen) break;
        int idx = atomic_fetch_add_explicit(&b->next, 1, memory_order_relaxed);
        if (idx >= b->count) break;
        const char *entry_url = b->items[idx].entry_url;
        const char *thumb_url = b->items[idx].thumb_url;
        wchar_t *wturl = utf8_to_wide((const uint8_t *)thumb_url, strlen(thumb_url));
        if (!wturl) continue;

        wchar_t dst_w[MAX_PATH];
        _snwprintf_s(dst_w, MAX_PATH, _TRUNCATE, L"%s\\pl_%u_%d.jpg", b->cache_dir, b->gen, idx);

        wchar_t cmd[2048];
        _snwprintf_s(cmd, 2048, _TRUNCATE,
            L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 6 --max-time 12 -o \"%s\" \"%s\"",
            b->sysdir, dst_w, wturl);
        free(wturl);

        DWORD err = 0;
        DWORD ec = run_hidden(cmd, &err);
        if (ec == 0) {
            WIN32_FILE_ATTRIBUTE_DATA fad;
            if (GetFileAttributesExW(dst_w, GetFileExInfoStandard, &fad) &&
                (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0)) {
                char dst_u8[MAX_PATH * 3];
                int dlen = WideCharToMultiByte(CP_UTF8, 0, dst_w, -1, dst_u8, (int)sizeof(dst_u8) - 1, NULL, NULL);
                if (dlen > 1) {
                    char msg[1024];
                    int mn = snprintf(msg, sizeof(msg), "%s\nfile:%s", entry_url, dst_u8);
                    if (mn > 0) push_thumb(msg, (size_t)mn);
                }
            }
        }
    }
    return 0;
}

static DWORD WINAPI pl_thumbs_thread(LPVOID param) {
    PlThumbJob *tj = (PlThumbJob *)param;
    FILE *f = _wfopen(tj->tsv_path, L"rb");
    if (!f) { free(tj); return 0; }

    PlThumbBatch *b = (PlThumbBatch *)calloc(1, sizeof(PlThumbBatch));
    if (!b) { fclose(f); free(tj); return 0; }
    b->gen = tj->gen;
    wcsncpy(b->cache_dir, tj->cache_dir, MAX_PATH - 1);
    DWORD sn = GetSystemDirectoryW(b->sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(b->sysdir, MAX_PATH, L"C:\\Windows\\System32");

    char line[4096];
    while (b->count < 200 && fgets(line, sizeof(line), f)) {
        size_t ll = strlen(line);
        while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = '\0';
        if (ll == 0) continue;

        char *cols[5] = { NULL, NULL, NULL, NULL, NULL };
        int nc = 0;
        char *p = line;
        cols[nc++] = p;
        while (*p && nc < 5) {
            if (*p == '\t') { *p = '\0'; cols[nc++] = p + 1; }
            p++;
        }
        if (nc < 5 || !cols[3] || !cols[4]) continue;
        if (!cols[3][0] || !cols[4][0] || strcmp(cols[4], "NA") == 0) continue;
        if (strncmp(cols[4], "http://", 7) != 0 && strncmp(cols[4], "https://", 8) != 0) continue;
        strncpy(b->items[b->count].entry_url, cols[3], sizeof(b->items[0].entry_url) - 1);
        strncpy(b->items[b->count].thumb_url, cols[4], sizeof(b->items[0].thumb_url) - 1);
        b->count++;
    }
    fclose(f);
    free(tj);

    if (b->count > 0) {
        enum { NWORK = 8 };
        HANDLE th[NWORK];
        int spawned = 0;
        int want = (b->count < NWORK) ? b->count : NWORK;
        for (int i = 0; i < want; i++) {
            th[spawned] = CreateThread(NULL, 0, pl_thumb_worker, b, 0, NULL);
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

static bool log_needs_cookies(const wchar_t *err_path) {
    if (!err_path || !err_path[0]) return false;
    FILE *f = _wfopen(err_path, L"rb");
    if (!f) return false;
    char buf[4096];
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    fclose(f);
    buf[n] = '\0';
    return strstr(buf, "age-restricted") != NULL ||
           strstr(buf, "confirm your age") != NULL ||
           strstr(buf, "Private video") != NULL ||
           strstr(buf, "Sign in to confirm") != NULL ||
           strstr(buf, "--cookies") != NULL;
}

static bool get_cookies_file(wchar_t *out, size_t cap) {
    if (!get_app_bin_dir(out, cap)) return false;
    for (int i = (int)wcslen(out) - 1; i >= 0; i--) {
        if (out[i] == L'\\' || out[i] == L'/') { out[i] = L'\0'; break; }
    }
    wcscat_s(out, cap, L"\\cookies.txt");
    DWORD attr = GetFileAttributesW(out);
    return (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY));
}

static bool is_playlist_url(const wchar_t *url) {
    if (!url) return false;
    return wcsstr(url, L"list=") != NULL ||
           wcsstr(url, L"/playlist") != NULL ||
           wcsstr(url, L"/playlists/") != NULL ||
           wcsstr(url, L"/sets/") != NULL ||
           wcsstr(url, L"/album/") != NULL;
}

static DWORD WINAPI yt_fetch_thread(LPVOID param) {
    YtJob *job = (YtJob *)param;
    DWORD exit_code = 1;
    wchar_t out_dir[MAX_PATH];
    if (job->dir && job->dir[0]) {
        wcsncpy(out_dir, job->dir, MAX_PATH - 1);
        out_dir[MAX_PATH - 1] = L'\0';
    } else {
        DWORD n = GetEnvironmentVariableW(L"USERPROFILE", out_dir, MAX_PATH - 32);
        if (n > 0 && n < MAX_PATH - 32) {
            wcscat(out_dir, L"\\Music\\bloodPlayer");
        } else {
            wcscpy(out_dir, L".\\YouTube");
        }
    }
    CreateDirectoryW(out_dir, NULL);
    int u8len = WideCharToMultiByte(CP_UTF8, 0, out_dir, -1, job->dir_utf8, (int)sizeof(job->dir_utf8) - 1, NULL, NULL);
    size_t dlen = (u8len > 1) ? (size_t)(u8len - 1) : 0;

    wchar_t ytdlp[MAX_PATH], ffmpeg[MAX_PATH];
    if (!find_tool(L"yt-dlp.exe", L"yt-dlp.yt-dlp", L"", ytdlp, MAX_PATH)) {
        bool is_save = job->save;
        free(job->url);
        free(job->dir);
        free(job);
        push_event(is_save ? 41 : 42, 2.0);
        return 0;
    }

    wchar_t log_path[MAX_PATH];
    log_path[0] = L'\0';
    if (get_app_bin_dir(log_path, MAX_PATH)) {
        for (int i = (int)wcslen(log_path) - 1; i >= 0; i--) {
            if (log_path[i] == L'\\' || log_path[i] == L'/') { log_path[i] = L'\0'; break; }
        }
        CreateDirectoryW(log_path, NULL);
        wcscat_s(log_path, MAX_PATH, L"\\yt_fetch.log");
    }

    if (!job->save) {
        // Streaming mode: download audio to temp cache (%LOCALAPPDATA%\bloodPlayer\streams)
        // and play it locally via file:<path> for reliable Media Foundation decoding, seeking, EQ, and visuals.
        wchar_t cache_base[MAX_PATH];
        wchar_t cache_dir[MAX_PATH];
        cache_base[0] = L'\0';
        cache_dir[0] = L'\0';
        DWORD ln = GetEnvironmentVariableW(L"LOCALAPPDATA", cache_base, MAX_PATH - 32);
        if (ln > 0 && ln < MAX_PATH - 32) {
            _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%s\\bloodPlayer", cache_base);
            CreateDirectoryW(cache_dir, NULL);
            _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%s\\bloodPlayer\\streams", cache_base);
            CreateDirectoryW(cache_dir, NULL);
        } else {
            ln = GetTempPathW(MAX_PATH - 32, cache_base);
            if (ln > 0 && ln < MAX_PATH - 32) {
                _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%sbloodPlayer", cache_base);
                CreateDirectoryW(cache_dir, NULL);
                _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%sbloodPlayer\\streams", cache_base);
                CreateDirectoryW(cache_dir, NULL);
            }
        }
        if (!cache_dir[0]) {
            if (log_path[0]) {
                FILE *lf = _wfopen(log_path, L"a");
                if (lf) { fprintf(lf, "\n[stream] failed to resolve cache dir\n"); fclose(lf); }
            }
            free(job->url); free(job->dir); free(job);
            push_event(42, 1.0);
            return 0;
        }

        if (is_playlist_url(job->url)) {
            uint32_t gen = atomic_fetch_add_explicit(&g_pl_gen, 1, memory_order_acq_rel) + 1;

            // Write flat-playlist output to playlist.tmp first so a failed fetch never wipes existing covers/playlist.tsv.
            wchar_t tsv_w[MAX_PATH];
            wchar_t tmp_tsv_w[MAX_PATH];
            _snwprintf_s(tsv_w, MAX_PATH, _TRUNCATE, L"%s\\playlist.tsv", cache_dir);
            _snwprintf_s(tmp_tsv_w, MAX_PATH, _TRUNCATE, L"%s\\playlist.tmp", cache_dir);

            SECURITY_ATTRIBUTES sa;
            memset(&sa, 0, sizeof(sa));
            sa.nLength = sizeof(sa);
            sa.bInheritHandle = TRUE;
            HANDLE out_h = CreateFileW(tmp_tsv_w, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            HANDLE err_h = INVALID_HANDLE_VALUE;
            if (log_path[0]) {
                err_h = CreateFileW(log_path, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            }
            if (out_h == INVALID_HANDLE_VALUE) {
                if (err_h != INVALID_HANDLE_VALUE) CloseHandle(err_h);
                free(job->url); free(job->dir); free(job);
                push_event(44, 1.0);
                return 0;
            }

            wchar_t cmd[4096];
            _snwprintf_s(cmd, 4096, _TRUNCATE,
                L"\"%s\" --flat-playlist --encoding utf-8 --print \"%%(title)s\t%%(uploader,channel)s\t%%(duration)s\t%%(url,webpage_url)s\t%%(thumbnails.0.url,thumbnail)s\" -- \"%s\"",
                ytdlp, job->url);

            STARTUPINFOW si;
            PROCESS_INFORMATION pi;
            memset(&si, 0, sizeof(si));
            memset(&pi, 0, sizeof(pi));
            si.cb = sizeof(si);
            si.dwFlags = STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES;
            si.wShowWindow = SW_HIDE;
            si.hStdOutput = out_h;
            si.hStdError = (err_h != INVALID_HANDLE_VALUE) ? err_h : NULL;

            BOOL started = CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
            CloseHandle(out_h);
            if (err_h != INVALID_HANDLE_VALUE) CloseHandle(err_h);
            if (started) {
                WaitForSingleObject(pi.hProcess, INFINITE);
                GetExitCodeProcess(pi.hProcess, &exit_code);
                CloseHandle(pi.hProcess);
                CloseHandle(pi.hThread);
            }

            WIN32_FILE_ATTRIBUTE_DATA fad;
            if (exit_code == 0 && GetFileAttributesExW(tmp_tsv_w, GetFileExInfoStandard, &fad) &&
                (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0)) {
                MoveFileExW(tmp_tsv_w, tsv_w, MOVEFILE_REPLACE_EXISTING);

                // Only clean previous playlist thumbnails/prefetches now that the new playlist succeeded.
                {
                    wchar_t pat[MAX_PATH];
                    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\pl_*", cache_dir);
                    WIN32_FIND_DATAW fd;
                    HANDLE fh = FindFirstFileW(pat, &fd);
                    if (fh != INVALID_HANDLE_VALUE) {
                        do {
                            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                            wchar_t oldf[MAX_PATH];
                            _snwprintf_s(oldf, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, fd.cFileName);
                            DeleteFileW(oldf);
                        } while (FindNextFileW(fh, &fd));
                        FindClose(fh);
                    }
                    _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\pre_*", cache_dir);
                    fh = FindFirstFileW(pat, &fd);
                    if (fh != INVALID_HANDLE_VALUE) {
                        do {
                            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                            wchar_t oldf[MAX_PATH];
                            _snwprintf_s(oldf, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, fd.cFileName);
                            DeleteFileW(oldf);
                        } while (FindNextFileW(fh, &fd));
                        FindClose(fh);
                    }
                }

                char tsv_u8[MAX_PATH * 3];
                int tlen = WideCharToMultiByte(CP_UTF8, 0, tsv_w, -1, tsv_u8, (int)sizeof(tsv_u8) - 1, NULL, NULL);
                if (tlen > 1) {
                    AcquireSRWLockExclusive(&g_lock);
                    size_t copy_n = ((size_t)(tlen - 1) < sizeof(g_picked_path)) ? (size_t)(tlen - 1) : sizeof(g_picked_path);
                    memcpy(g_picked_path, tsv_u8, copy_n);
                    g_picked_len = copy_n;
                    ReleaseSRWLockExclusive(&g_lock);
                    push_event(44, 0.0);

                    // Download playlist covers asynchronously so playback starts immediately.
                    PlThumbJob *tj = (PlThumbJob *)calloc(1, sizeof(PlThumbJob));
                    if (tj) {
                        wcsncpy(tj->tsv_path, tsv_w, MAX_PATH - 1);
                        wcsncpy(tj->cache_dir, cache_dir, MAX_PATH - 1);
                        tj->gen = gen;
                        HANDLE tth = CreateThread(NULL, 0, pl_thumbs_thread, tj, 0, NULL);
                        if (tth) CloseHandle(tth);
                        else free(tj);
                    }
                    free(job->url); free(job->dir); free(job);
                    return 0;
                }
            }
            DeleteFileW(tmp_tsv_w);
            if (log_path[0]) {
                FILE *lf = _wfopen(log_path, L"a");
                if (lf) {
                    fprintf(lf, "\n[playlist] started=%d exit=%lu\n", (int)started, (unsigned long)exit_code);
                    fclose(lf);
                }
            }
            push_event(44, 1.0);
            free(job->url); free(job->dir); free(job);
            return 0;
        }

        // Assign a unique generation ID so concurrent fetches and active playback never collide on stream_<gen>.*
        uint32_t my_gen = atomic_fetch_add_explicit(&g_fetch_gen, 1, memory_order_acq_rel) + 1;

        // Best-effort cleanup of older stream.* / stream_* files (locked currently-playing file is skipped and cleaned next time).
        {
            wchar_t pat[MAX_PATH];
            wchar_t keep_prefix[32];
            _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\stream*", cache_dir);
            _snwprintf_s(keep_prefix, 32, _TRUNCATE, L"stream_%u.", my_gen);
            size_t klen = wcslen(keep_prefix);
            WIN32_FIND_DATAW fd;
            HANDLE fh = FindFirstFileW(pat, &fd);
            if (fh != INVALID_HANDLE_VALUE) {
                do {
                    if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                    if (_wcsnicmp(fd.cFileName, keep_prefix, klen) == 0) continue;
                    wchar_t oldf[MAX_PATH];
                    _snwprintf_s(oldf, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, fd.cFileName);
                    DeleteFileW(oldf);
                } while (FindNextFileW(fh, &fd));
                FindClose(fh);
            }
        }

        bool have_ff = find_tool(L"ffmpeg.exe", L"yt-dlp.FFmpeg", L"ffmpeg-", ffmpeg, MAX_PATH);
        wchar_t fmt_arg[MAX_PATH + 192];
        if (have_ff) {
            for (int i = (int)wcslen(ffmpeg) - 1; i >= 0; i--) {
                if (ffmpeg[i] == L'\\' || ffmpeg[i] == L'/') { ffmpeg[i] = L'\0'; break; }
            }
            // Skip redundant `-x --audio-format m4a` when downloading native m4a/mp3 so ffmpeg isn't invoked to remux audio.
            _snwprintf_s(fmt_arg, MAX_PATH + 192, _TRUNCATE,
                L"--no-warnings --no-part --no-continue --force-overwrites --concurrent-fragments 4 --ffmpeg-location \"%s\" -f \"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio\" --write-thumbnail --convert-thumbnails jpg", ffmpeg);
        } else {
            _snwprintf_s(fmt_arg, MAX_PATH + 192, _TRUNCATE,
                L"--no-warnings --no-part --no-continue --force-overwrites --concurrent-fragments 4 -f \"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio\" --write-thumbnail");
        }

        wchar_t cookies_file[MAX_PATH];
        bool have_cookies_file = get_cookies_file(cookies_file, MAX_PATH);
        wchar_t cookie_arg[MAX_PATH + 32];
        if (have_cookies_file) {
            _snwprintf_s(cookie_arg, MAX_PATH + 32, _TRUNCATE, L" --cookies \"%s\"", cookies_file);
        } else {
            cookie_arg[0] = L'\0';
        }

        const wchar_t *cookie_tries[4] = {
            L"",
            L" --cookies-from-browser firefox",
            L" --cookies-from-browser edge",
            L" --cookies-from-browser chrome",
        };
        int max_tries = have_cookies_file ? 1 : 4;
        char outbuf[8192];
        size_t total = 0;
        BOOL started = FALSE;

        for (int attempt = 0; attempt < max_tries; attempt++) {
            const wchar_t *c_opt = have_cookies_file ? cookie_arg : cookie_tries[attempt];
            SECURITY_ATTRIBUTES sa;
            memset(&sa, 0, sizeof(sa));
            sa.nLength = sizeof(sa);
            sa.bInheritHandle = TRUE;
            HANDLE rd = NULL, wr = NULL;
            if (!CreatePipe(&rd, &wr, &sa, 0)) {
                free(job->url); free(job->dir); free(job);
                push_event(42, 1.0);
                return 0;
            }
            SetHandleInformation(rd, HANDLE_FLAG_INHERIT, 0);

            HANDLE err_h = INVALID_HANDLE_VALUE;
            if (log_path[0]) {
                err_h = CreateFileW(log_path, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
            }

            wchar_t cmd[4096];
            _snwprintf_s(cmd, 4096, _TRUNCATE,
                L"\"%s\" --no-playlist --encoding utf-8 %s%s -o \"stream_%u.%%(ext)s\" -P \"%s\" --print \"%%(title)s\" --print \"%%(artist,uploader)s\" --print \"%%(duration)s\" --print \"after_move:filepath\" --no-simulate -- \"%s\"",
                ytdlp, fmt_arg, c_opt, my_gen, cache_dir, job->url);

            STARTUPINFOW si;
            PROCESS_INFORMATION pi;
            memset(&si, 0, sizeof(si));
            memset(&pi, 0, sizeof(pi));
            si.cb = sizeof(si);
            si.dwFlags = STARTF_USESHOWWINDOW | STARTF_USESTDHANDLES;
            si.wShowWindow = SW_HIDE;
            si.hStdOutput = wr;
            si.hStdError = (err_h != INVALID_HANDLE_VALUE) ? err_h : NULL;

            total = 0;
            started = CreateProcessW(NULL, cmd, NULL, NULL, TRUE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
            CloseHandle(wr);
            if (err_h != INVALID_HANDLE_VALUE) CloseHandle(err_h);
            if (started) {
                DWORD got = 0;
                while (total < sizeof(outbuf) - 1 && ReadFile(rd, outbuf + total, (DWORD)(sizeof(outbuf) - 1 - total), &got, NULL) && got > 0) {
                    total += got;
                }
                outbuf[total] = '\0';
                WaitForSingleObject(pi.hProcess, INFINITE);
                GetExitCodeProcess(pi.hProcess, &exit_code);
                CloseHandle(pi.hProcess);
                CloseHandle(pi.hThread);
            }
            CloseHandle(rd);

            if (exit_code == 0 || !log_needs_cookies(log_path)) break;
            if (atomic_load_explicit(&g_fetch_gen, memory_order_acquire) != my_gen) break;
        }

        // If a newer track was requested while we were downloading, discard this stale result.
        if (atomic_load_explicit(&g_fetch_gen, memory_order_acquire) != my_gen) {
            free(job->url);
            free(job->dir);
            free(job);
            return 0;
        }

        // Parse stdout lines: title, artist, duration, filepath
        char lines[8][1024];
        int nlines = 0;
        if (total > 0) {
            size_t pos = 0;
            while (pos < total && nlines < 8) {
                size_t len = 0;
                while (pos < total && outbuf[pos] != '\n') {
                    char c = outbuf[pos++];
                    if (c != '\r' && len < sizeof(lines[0]) - 1) lines[nlines][len++] = c;
                }
                if (pos < total && outbuf[pos] == '\n') pos++;
                lines[nlines][len] = '\0';
                nlines++;
            }
            while (nlines > 0 && lines[nlines - 1][0] == '\0') nlines--;
        }

        // Resolve final local file path (last stdout line if it exists, otherwise stream_<gen>.* without .part/.ytdl/images)
        wchar_t final_w[MAX_PATH];
        final_w[0] = L'\0';
        if (exit_code == 0 && nlines >= 4) {
            wchar_t *cand = utf8_to_wide((const uint8_t *)lines[nlines - 1], strlen(lines[nlines - 1]));
            if (cand) {
                WIN32_FILE_ATTRIBUTE_DATA fad;
                if (GetFileAttributesExW(cand, GetFileExInfoStandard, &fad) &&
                    !(fad.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) &&
                    (fad.nFileSizeHigh > 0 || fad.nFileSizeLow > 0)) {
                    wcsncpy(final_w, cand, MAX_PATH - 1);
                    final_w[MAX_PATH - 1] = L'\0';
                }
                free(cand);
            }
        }
        if (exit_code == 0 && !final_w[0]) {
            wchar_t pat[MAX_PATH];
            _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\stream_%u.*", cache_dir, my_gen);
            WIN32_FIND_DATAW fd;
            HANDLE fh = FindFirstFileW(pat, &fd);
            if (fh != INVALID_HANDLE_VALUE) {
                do {
                    if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                    if (fd.nFileSizeHigh == 0 && fd.nFileSizeLow == 0) continue;
                    const wchar_t *dot = wcsrchr(fd.cFileName, L'.');
                    if (dot && (_wcsicmp(dot, L".part") == 0 || _wcsicmp(dot, L".ytdl") == 0 ||
                                _wcsicmp(dot, L".jpg") == 0 || _wcsicmp(dot, L".jpeg") == 0 ||
                                _wcsicmp(dot, L".png") == 0 || _wcsicmp(dot, L".webp") == 0)) continue;
                    _snwprintf_s(final_w, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, fd.cFileName);
                    break;
                } while (FindNextFileW(fh, &fd));
                FindClose(fh);
            }
        }

        // Look for downloaded thumbnail (stream_<gen>.jpg / .jpeg / .png / .webp) — already unique per fetch.
        wchar_t thumb_w[MAX_PATH];
        thumb_w[0] = L'\0';
        if (exit_code == 0) {
            const wchar_t *exts[4] = { L"jpg", L"jpeg", L"png", L"webp" };
            for (int i = 0; i < 4; i++) {
                wchar_t cand[MAX_PATH];
                _snwprintf_s(cand, MAX_PATH, _TRUNCATE, L"%s\\stream_%u.%s", cache_dir, my_gen, exts[i]);
                DWORD attr = GetFileAttributesW(cand);
                if (attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_DIRECTORY)) {
                    wcsncpy(thumb_w, cand, MAX_PATH - 1);
                    thumb_w[MAX_PATH - 1] = L'\0';
                    break;
                }
            }
        }

        if (exit_code == 0 && final_w[0]) {
            char file_u8[MAX_PATH * 3];
            char thumb_u8[MAX_PATH * 3];
            thumb_u8[0] = '\0';
            int flen = WideCharToMultiByte(CP_UTF8, 0, final_w, -1, file_u8, (int)sizeof(file_u8) - 1, NULL, NULL);
            if (thumb_w[0]) {
                int tlen = WideCharToMultiByte(CP_UTF8, 0, thumb_w, -1, thumb_u8, (int)sizeof(thumb_u8) - 1, NULL, NULL);
                if (tlen <= 1) thumb_u8[0] = '\0';
            }
            if (flen > 1) {
                const char *title = (nlines >= 1) ? lines[0] : "";
                const char *artist = (nlines >= 2) ? lines[1] : "";
                const char *dur = (nlines >= 3) ? lines[2] : "0";
                char packed[4096];
                int pn = thumb_u8[0]
                    ? snprintf(packed, sizeof(packed), "%s\n%s\n%s\nfile:%s\nfile:%s", title, artist, dur, file_u8, thumb_u8)
                    : snprintf(packed, sizeof(packed), "%s\n%s\n%s\nfile:%s", title, artist, dur, file_u8);
                if (pn > 0) {
                    size_t plen = ((size_t)pn < sizeof(packed)) ? (size_t)pn : sizeof(packed) - 1;
                    AcquireSRWLockExclusive(&g_lock);
                    size_t copy_n = (plen < sizeof(g_picked_path)) ? plen : sizeof(g_picked_path);
                    memcpy(g_picked_path, packed, copy_n);
                    g_picked_len = copy_n;
                    ReleaseSRWLockExclusive(&g_lock);
                    push_event(42, 0.0);
                    free(job->url);
                    free(job->dir);
                    free(job);
                    return 0;
                }
            }
        }

        if (log_path[0]) {
            FILE *lf = _wfopen(log_path, L"a");
            if (lf) {
                fprintf(lf, "\n[stream] have_ff=%d started=%d exit=%lu stdout_bytes=%zu nlines=%d found_file=%d\n",
                    (int)have_ff, (int)started, (unsigned long)exit_code, total, nlines, (int)(final_w[0] != L'\0'));
                fclose(lf);
            }
        }
        push_event(42, 1.0);
        free(job->url);
        free(job->dir);
        free(job);
        return 0;
    }

    bool have_ff = find_tool(L"ffmpeg.exe", L"yt-dlp.FFmpeg", L"ffmpeg-", ffmpeg, MAX_PATH);
    wchar_t ff_arg[MAX_PATH + 32];
    ff_arg[0] = L'\0';
    if (have_ff) {
        for (int i = (int)wcslen(ffmpeg) - 1; i >= 0; i--) {
            if (ffmpeg[i] == L'\\' || ffmpeg[i] == L'/') { ffmpeg[i] = L'\0'; break; }
        }
        _snwprintf_s(ff_arg, MAX_PATH + 32, _TRUNCATE, L" --ffmpeg-location \"%s\"", ffmpeg);
    }

    wchar_t cmd[4096];
    if (have_ff) {
        _snwprintf_s(cmd, 4096, _TRUNCATE,
            L"\"%s\"%s -f \"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio\" -x --audio-format mp3 --audio-quality 0 --embed-thumbnail --add-metadata -o \"%%(playlist_title&{}/|)s%%(artist,uploader)s - %%(title)s.%%(ext)s\" -P \"%s\" -- \"%s\"",
            ytdlp, ff_arg, out_dir, job->url);
    } else {
        // Without ffmpeg, download native m4a/mp3 directly (Media Foundation plays them natively)
        _snwprintf_s(cmd, 4096, _TRUNCATE,
            L"\"%s\" -f \"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio\" -o \"%%(playlist_title&{}/|)s%%(artist,uploader)s - %%(title)s.%%(ext)s\" -P \"%s\" -- \"%s\"",
            ytdlp, out_dir, job->url);
    }

    SECURITY_ATTRIBUTES sa;
    memset(&sa, 0, sizeof(sa));
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = TRUE;
    HANDLE err_h = INVALID_HANDLE_VALUE;
    if (log_path[0]) {
        err_h = CreateFileW(log_path, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    }

    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW | ((err_h != INVALID_HANDLE_VALUE) ? STARTF_USESTDHANDLES : 0);
    si.wShowWindow = SW_HIDE;
    if (err_h != INVALID_HANDLE_VALUE) {
        si.hStdOutput = err_h;
        si.hStdError = err_h;
    }

    BOOL started = CreateProcessW(NULL, cmd, NULL, NULL, (err_h != INVALID_HANDLE_VALUE), CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
    if (err_h != INVALID_HANDLE_VALUE) CloseHandle(err_h);
    if (started) {
        WaitForSingleObject(pi.hProcess, INFINITE);
        GetExitCodeProcess(pi.hProcess, &exit_code);
        CloseHandle(pi.hProcess);
        CloseHandle(pi.hThread);
    }

    if (exit_code == 0 && dlen > 0) {
        AcquireSRWLockExclusive(&g_lock);
        memcpy(g_picked_path, job->dir_utf8, dlen);
        g_picked_len = dlen;
        ReleaseSRWLockExclusive(&g_lock);
        push_event(41, 0.0);
    } else {
        if (log_path[0]) {
            FILE *lf = _wfopen(log_path, L"a");
            if (lf) {
                fprintf(lf, "\n[save] have_ff=%d started=%d exit=%lu\n", (int)have_ff, (int)started, (unsigned long)exit_code);
                fclose(lf);
            }
        }
        push_event(41, 1.0);
    }
    free(job->url);
    free(job->dir);
    free(job);
    return 0;
}

typedef struct PreJob {
    wchar_t *url;
    char url_u8[512];
    uint32_t pl_gen;
    uint32_t seq;
} PreJob;

static DWORD WINAPI yt_prefetch_thread(LPVOID param) {
    PreJob *pj = (PreJob *)param;
    if (atomic_load_explicit(&g_pl_gen, memory_order_acquire) != pj->pl_gen) {
        free(pj->url); free(pj); return 0;
    }

    wchar_t cache_base[MAX_PATH];
    wchar_t cache_dir[MAX_PATH];
    cache_base[0] = L'\0';
    cache_dir[0] = L'\0';
    DWORD ln = GetEnvironmentVariableW(L"LOCALAPPDATA", cache_base, MAX_PATH - 32);
    if (ln > 0 && ln < MAX_PATH - 32) {
        _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%s\\bloodPlayer\\streams", cache_base);
    } else {
        ln = GetTempPathW(MAX_PATH - 32, cache_base);
        if (ln > 0 && ln < MAX_PATH - 32) {
            _snwprintf_s(cache_dir, MAX_PATH, _TRUNCATE, L"%sbloodPlayer\\streams", cache_base);
        }
    }
    if (!cache_dir[0]) { free(pj->url); free(pj); return 0; }
    CreateDirectoryW(cache_dir, NULL);

    wchar_t ytdlp[MAX_PATH];
    if (!find_tool(L"yt-dlp.exe", L"yt-dlp.yt-dlp", L"", ytdlp, MAX_PATH)) {
        free(pj->url); free(pj); return 0;
    }

    wchar_t log_path[MAX_PATH];
    log_path[0] = L'\0';
    if (get_app_bin_dir(log_path, MAX_PATH)) {
        for (int i = (int)wcslen(log_path) - 1; i >= 0; i--) {
            if (log_path[i] == L'\\' || log_path[i] == L'/') { log_path[i] = L'\0'; break; }
        }
        wcscat_s(log_path, MAX_PATH, L"\\yt_fetch.log");
    }

    wchar_t err_tmp[MAX_PATH];
    _snwprintf_s(err_tmp, MAX_PATH, _TRUNCATE, L"%s\\pre_%u_%u.err", cache_dir, pj->pl_gen, pj->seq);

    wchar_t cookies_file[MAX_PATH];
    bool have_cookies_file = get_cookies_file(cookies_file, MAX_PATH);
    wchar_t cookie_arg[MAX_PATH + 32];
    if (have_cookies_file) {
        _snwprintf_s(cookie_arg, MAX_PATH + 32, _TRUNCATE, L" --cookies \"%s\"", cookies_file);
    } else {
        cookie_arg[0] = L'\0';
    }

    const wchar_t *cookie_tries[4] = {
        L"",
        L" --cookies-from-browser firefox",
        L" --cookies-from-browser edge",
        L" --cookies-from-browser chrome",
    };
    int max_tries = have_cookies_file ? 1 : 4;
    DWORD ec = 1;
    BOOL started = FALSE;
    for (int attempt = 0; attempt < max_tries; attempt++) {
        if (atomic_load_explicit(&g_pl_gen, memory_order_acquire) != pj->pl_gen) break;
        const wchar_t *c_opt = have_cookies_file ? cookie_arg : cookie_tries[attempt];
        SECURITY_ATTRIBUTES sa;
        memset(&sa, 0, sizeof(sa));
        sa.nLength = sizeof(sa);
        sa.bInheritHandle = TRUE;
        HANDLE err_h = CreateFileW(err_tmp, GENERIC_WRITE, FILE_SHARE_READ, &sa, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);

        wchar_t cmd[4096];
        _snwprintf_s(cmd, 4096, _TRUNCATE,
            L"\"%s\" --no-playlist --no-part --no-continue --force-overwrites --concurrent-fragments 4 --encoding utf-8%s -f \"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio\" -o \"pre_%u_%u.%%(ext)s\" -P \"%s\" -- \"%s\"",
            ytdlp, c_opt, pj->pl_gen, pj->seq, cache_dir, pj->url);

        STARTUPINFOW si;
        PROCESS_INFORMATION pi;
        memset(&si, 0, sizeof(si));
        memset(&pi, 0, sizeof(pi));
        si.cb = sizeof(si);
        si.dwFlags = STARTF_USESHOWWINDOW | ((err_h != INVALID_HANDLE_VALUE) ? STARTF_USESTDHANDLES : 0);
        si.wShowWindow = SW_HIDE;
        if (err_h != INVALID_HANDLE_VALUE) {
            si.hStdOutput = NULL;
            si.hStdError = err_h;
        }

        started = CreateProcessW(NULL, cmd, NULL, NULL, (err_h != INVALID_HANDLE_VALUE), CREATE_NO_WINDOW, NULL, NULL, &si, &pi);
        if (err_h != INVALID_HANDLE_VALUE) CloseHandle(err_h);
        if (started) {
            WaitForSingleObject(pi.hProcess, INFINITE);
            GetExitCodeProcess(pi.hProcess, &ec);
            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
        }
        if (ec == 0 || !log_needs_cookies(err_tmp)) break;
    }
    free(pj->url);

    bool found = false;
    if (ec == 0 && atomic_load_explicit(&g_pl_gen, memory_order_acquire) == pj->pl_gen) {
        wchar_t pat[MAX_PATH];
        _snwprintf_s(pat, MAX_PATH, _TRUNCATE, L"%s\\pre_%u_%u.*", cache_dir, pj->pl_gen, pj->seq);
        WIN32_FIND_DATAW fd;
        HANDLE fh = FindFirstFileW(pat, &fd);
        if (fh != INVALID_HANDLE_VALUE) {
            do {
                if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) continue;
                if (fd.nFileSizeHigh == 0 && fd.nFileSizeLow == 0) continue;
                const wchar_t *dot = wcsrchr(fd.cFileName, L'.');
                if (dot && (_wcsicmp(dot, L".part") == 0 || _wcsicmp(dot, L".ytdl") == 0 || _wcsicmp(dot, L".err") == 0)) continue;
                wchar_t full_w[MAX_PATH];
                _snwprintf_s(full_w, MAX_PATH, _TRUNCATE, L"%s\\%s", cache_dir, fd.cFileName);
                char u8[MAX_PATH * 3];
                int fl = WideCharToMultiByte(CP_UTF8, 0, full_w, -1, u8, (int)sizeof(u8) - 1, NULL, NULL);
                if (fl > 1) {
                    char msg[1536];
                    int mn = snprintf(msg, sizeof(msg), "%s\nfile:%s", pj->url_u8, u8);
                    if (mn > 0) push_pre(msg, (size_t)mn);
                    found = true;
                }
                break;
            } while (FindNextFileW(fh, &fd));
            FindClose(fh);
        }
    }

    // Only append to yt_fetch.log when prefetch actually failed (never wipe previous errors).
    if ((!started || ec != 0 || !found) &&
        atomic_load_explicit(&g_pl_gen, memory_order_acquire) == pj->pl_gen &&
        log_path[0]) {
        AcquireSRWLockExclusive(&g_lock);
        FILE *lf = _wfopen(log_path, L"a");
        if (lf) {
            fprintf(lf, "\n[prefetch seq=%u] started=%d exit=%lu found=%d url=%s\n",
                (unsigned)pj->seq, (int)started, (unsigned long)ec, (int)found, pj->url_u8);
            FILE *ef = _wfopen(err_tmp, L"rb");
            if (ef) {
                char ebuf[1024];
                size_t got;
                while ((got = fread(ebuf, 1, sizeof(ebuf), ef)) > 0) fwrite(ebuf, 1, got, lf);
                fclose(ef);
            }
            fclose(lf);
        }
        ReleaseSRWLockExclusive(&g_lock);
    }
    DeleteFileW(err_tmp);
    free(pj);
    return 0;
}

void bl_yt_prefetch(const uint8_t *url, uint64_t un) {
    if (!url || un == 0) return;
    PreJob *pj = (PreJob *)calloc(1, sizeof(PreJob));
    if (!pj) return;
    pj->url = utf8_to_wide(url, un);
    if (!pj->url) { free(pj); return; }
    size_t copy_n = (un < sizeof(pj->url_u8) - 1) ? (size_t)un : sizeof(pj->url_u8) - 1;
    memcpy(pj->url_u8, url, copy_n);
    pj->url_u8[copy_n] = '\0';
    pj->pl_gen = atomic_load_explicit(&g_pl_gen, memory_order_acquire);
    pj->seq = atomic_fetch_add_explicit(&g_pre_seq, 1, memory_order_acq_rel) + 1;
    HANDLE th = CreateThread(NULL, 0, yt_prefetch_thread, pj, 0, NULL);
    if (th) CloseHandle(th);
    else { free(pj->url); free(pj); }
}

void bl_yt_cancel(void) {
    atomic_fetch_add_explicit(&g_pl_gen, 1, memory_order_acq_rel);
    atomic_fetch_add_explicit(&g_fetch_gen, 1, memory_order_acq_rel);
}

void bl_yt_fetch(const uint8_t *url, uint64_t un, const uint8_t *dir, uint64_t dn, int32_t save) {
    if (!url || un == 0) return;
    YtJob *job = (YtJob *)calloc(1, sizeof(YtJob));
    if (!job) return;
    job->url = utf8_to_wide(url, un);
    job->dir = (dir && dn > 0) ? utf8_to_wide(dir, dn) : NULL;
    job->save = (save != 0);
    if (!job->url) {
        free(job->dir);
        free(job);
        push_event(save ? 41 : 42, 1.0);
        return;
    }
    HANDLE th = CreateThread(NULL, 0, yt_fetch_thread, job, 0, NULL);
    if (th) CloseHandle(th);
    else {
        free(job->url);
        free(job->dir);
        free(job);
        push_event(save ? 41 : 42, 1.0);
    }
}

static void yt_install_log(const wchar_t *bin_dir, const char *step, DWORD code, DWORD err) {
    wchar_t log_path[MAX_PATH];
    wcsncpy(log_path, bin_dir, MAX_PATH - 1);
    log_path[MAX_PATH - 1] = L'\0';
    for (int i = (int)wcslen(log_path) - 1; i >= 0; i--) {
        if (log_path[i] == L'\\' || log_path[i] == L'/') { log_path[i] = L'\0'; break; }
    }
    wcscat_s(log_path, MAX_PATH, L"\\yt_install.log");
    FILE *f = _wfopen(log_path, L"a");
    if (f) {
        fprintf(f, "%s: exit=%lu err=%lu\n", step, (unsigned long)code, (unsigned long)err);
        fclose(f);
    }
}

static DWORD run_hidden(wchar_t *cmd, DWORD *out_err) {
    STARTUPINFOW si;
    PROCESS_INFORMATION pi;
    memset(&si, 0, sizeof(si));
    memset(&pi, 0, sizeof(pi));
    si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_HIDE;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) {
        if (out_err) *out_err = GetLastError();
        return (DWORD)-1;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD exit_code = 1;
    GetExitCodeProcess(pi.hProcess, &exit_code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    if (out_err) *out_err = 0;
    return exit_code;
}

static DWORD WINAPI yt_install_thread(LPVOID param) {
    (void)param;
    wchar_t bin_dir[MAX_PATH];
    if (!get_app_bin_dir(bin_dir, MAX_PATH)) {
        push_event(43, 1.0);
        return 0;
    }
    wchar_t parent[MAX_PATH];
    wcsncpy(parent, bin_dir, MAX_PATH - 1);
    parent[MAX_PATH - 1] = L'\0';
    for (int i = (int)wcslen(parent) - 1; i >= 0; i--) {
        if (parent[i] == L'\\' || parent[i] == L'/') { parent[i] = L'\0'; break; }
    }
    CreateDirectoryW(parent, NULL);
    if (!CreateDirectoryW(bin_dir, NULL) && GetLastError() != ERROR_ALREADY_EXISTS) {
        yt_install_log(bin_dir, "mkdir", 1, GetLastError());
    }

    wchar_t tmp_path[MAX_PATH];
    wchar_t dst_path[MAX_PATH];
    _snwprintf_s(tmp_path, MAX_PATH, _TRUNCATE, L"%s\\yt-dlp.exe.tmp", bin_dir);
    _snwprintf_s(dst_path, MAX_PATH, _TRUNCATE, L"%s\\yt-dlp.exe", bin_dir);

    wchar_t sysdir[MAX_PATH];
    DWORD sn = GetSystemDirectoryW(sysdir, MAX_PATH);
    if (sn == 0 || sn >= MAX_PATH) wcscpy_s(sysdir, MAX_PATH, L"C:\\Windows\\System32");

    const wchar_t *url = L"https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe";
    wchar_t cmd[2048];
    DWORD err = 0;
    DWORD exit_code = 1;

    // 1. Built-in curl.exe with --ssl-no-revoke (fixes Windows Schannel exit=35 when OCSP/CRL is blocked)
    _snwprintf_s(cmd, 2048, _TRUNCATE,
        L"\"%s\\curl.exe\" -fsSL --ssl-no-revoke --connect-timeout 15 --max-time 180 --retry 2 -o \"%s\" \"%s\"",
        sysdir, tmp_path, url);
    exit_code = run_hidden(cmd, &err);
    if (exit_code == 0 && GetFileAttributesW(tmp_path) != INVALID_FILE_ATTRIBUTES) {
        if (MoveFileExW(tmp_path, dst_path, MOVEFILE_REPLACE_EXISTING) ||
            (CopyFileW(tmp_path, dst_path, FALSE) && DeleteFileW(tmp_path))) {
            push_event(43, 0.0);
            return 0;
        }
        yt_install_log(bin_dir, "move_curl", 1, GetLastError());
    } else {
        yt_install_log(bin_dir, "curl", exit_code, err);
    }
    DeleteFileW(tmp_path);

    // 2. Fallback: winget (if available)
    wchar_t winget_cmd[1024];
    _snwprintf_s(winget_cmd, 1024, _TRUNCATE,
        L"winget.exe install -e --id yt-dlp.yt-dlp --accept-source-agreements --accept-package-agreements --silent");
    DWORD wg_code = run_hidden(winget_cmd, &err);
    wchar_t found[MAX_PATH];
    if (wg_code == 0 || find_tool(L"yt-dlp.exe", L"yt-dlp.yt-dlp", L"", found, MAX_PATH)) {
        if (find_tool(L"yt-dlp.exe", L"yt-dlp.yt-dlp", L"", found, MAX_PATH)) {
            push_event(43, 0.0);
            return 0;
        }
    }
    yt_install_log(bin_dir, "winget", wg_code, err);

    // 3. Fallback: built-in PowerShell Invoke-WebRequest (TLS 1.2)
    _snwprintf_s(cmd, 2048, _TRUNCATE,
        L"\"%s\\WindowsPowerShell\\v1.0\\powershell.exe\" -NoProfile -Command \"[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -UseBasicParsing -Uri '%s' -OutFile '%s'\"",
        sysdir, url, tmp_path);
    exit_code = run_hidden(cmd, &err);
    if (exit_code == 0 && GetFileAttributesW(tmp_path) != INVALID_FILE_ATTRIBUTES) {
        if (MoveFileExW(tmp_path, dst_path, MOVEFILE_REPLACE_EXISTING) ||
            (CopyFileW(tmp_path, dst_path, FALSE) && DeleteFileW(tmp_path))) {
            push_event(43, 0.0);
            return 0;
        }
        yt_install_log(bin_dir, "move_ps", 1, GetLastError());
    } else {
        yt_install_log(bin_dir, "powershell", exit_code, err);
    }
    DeleteFileW(tmp_path);
    push_event(43, 1.0);
    return 0;
}

void bl_yt_install(void) {
    HANDLE th = CreateThread(NULL, 0, yt_install_thread, NULL, 0, NULL);
    if (th) CloseHandle(th);
    else push_event(43, 1.0);
}

void bl_now(const uint8_t *name, uint64_t nn, const uint8_t *by, uint64_t bn, const uint8_t *album, uint64_t an, double length, double at, int32_t state) {
    (void)album; (void)an; (void)length; (void)at; (void)state;
    find_our_hwnd();
    if (!g_hwnd) return;
    if (nn == 0) {
        SetWindowTextW(g_hwnd, L"bloodPlayer");
        return;
    }
    char buf[512];
    int len = 0;
    if (bn > 0) {
        len = snprintf(buf, sizeof(buf), "%.*s — %.*s · bloodPlayer", (int)nn, (const char *)name, (int)bn, (const char *)by);
    } else {
        len = snprintf(buf, sizeof(buf), "%.*s · bloodPlayer", (int)nn, (const char *)name);
    }
    if (len > 0) {
        wchar_t *wt = utf8_to_wide((const uint8_t *)buf, (uint64_t)len);
        if (wt) {
            SetWindowTextW(g_hwnd, wt);
            free(wt);
        }
    }
}

int32_t bl_next(double *value) {
    int32_t what = 0;
    AcquireSRWLockExclusive(&g_lock);
    if (g_qtail != g_qhead) {
        what = g_queue[g_qtail].what;
        if (value) *value = g_queue[g_qtail].value;
        g_qtail = (g_qtail + 1u) % EV_CAP;
    }
    ReleaseSRWLockExclusive(&g_lock);
    return what;
}

uint64_t bl_path(uint8_t *out, uint64_t room) {
    if (!out || room == 0) return 0;
    AcquireSRWLockExclusive(&g_lock);
    uint64_t n = (g_picked_len < room) ? (uint64_t)g_picked_len : room;
    if (n > 0) memcpy(out, g_picked_path, (size_t)n);
    g_picked_len = 0;
    ReleaseSRWLockExclusive(&g_lock);
    return n;
}

uint64_t bl_resources(uint8_t *out, uint64_t room) {
    if (!out || room == 0) return 0;
    wchar_t path[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, path, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) return 0;
    // Strip executable filename to get directory containing fonts/
    for (int i = (int)len - 1; i >= 0; i--) {
        if (path[i] == L'\\' || path[i] == L'/') {
            path[i] = L'\0';
            break;
        }
    }
    int n = WideCharToMultiByte(CP_UTF8, 0, path, -1, (char *)out, (int)room, NULL, NULL);
    return (n > 1) ? (uint64_t)(n - 1) : 0;
}

double bl_memory(void) {
    PROCESS_MEMORY_COUNTERS pmc;
    if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) {
        return (double)pmc.WorkingSetSize / (1024.0 * 1024.0);
    }
    return 0.0;
}

double bl_cpu(void) {
    static ULARGE_INTEGER last_wall = {0}, last_cpu = {0};
    FILETIME ft_create, ft_exit, ft_kernel, ft_user, ft_now;
    GetSystemTimeAsFileTime(&ft_now);
    if (!GetProcessTimes(GetCurrentProcess(), &ft_create, &ft_exit, &ft_kernel, &ft_user)) return 0.0;
    ULARGE_INTEGER wall, cpu;
    wall.LowPart = ft_now.dwLowDateTime; wall.HighPart = ft_now.dwHighDateTime;
    ULARGE_INTEGER k, u;
    k.LowPart = ft_kernel.dwLowDateTime; k.HighPart = ft_kernel.dwHighDateTime;
    u.LowPart = ft_user.dwLowDateTime; u.HighPart = ft_user.dwHighDateTime;
    cpu.QuadPart = k.QuadPart + u.QuadPart;
    double pct = 0.0;
    if (last_wall.QuadPart != 0 && wall.QuadPart > last_wall.QuadPart) {
        pct = (double)(cpu.QuadPart - last_cpu.QuadPart) * 100.0 / (double)(wall.QuadPart - last_wall.QuadPart);
    }
    last_wall = wall;
    last_cpu = cpu;
    return pct;
}

void bl_leave(void) {
    if (g_media_tid != 0) {
        PostThreadMessageW(g_media_tid, WM_QUIT, 0, 0);
        if (g_media_thread) {
            WaitForSingleObject(g_media_thread, 500);
            CloseHandle(g_media_thread);
            g_media_thread = NULL;
        }
        g_media_tid = 0;
    }
}
