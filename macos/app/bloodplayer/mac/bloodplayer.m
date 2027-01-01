// What the window toolkit leaves out, in one small file: Now Playing and the media keys, the menu bar, dragging the window
// by its empty parts, remembering its place, choosing folders, textures for the visuals. All of it is called on the main
// thread but bl_wake, bl_visible and the textures.
#import <Cocoa/Cocoa.h>
#import <MediaPlayer/MediaPlayer.h>
#import <CoreAudio/CoreAudio.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <malloc/malloc.h>
#include <notify.h>
#include <sys/mman.h>
#include <sys/resource.h>

uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);
float blood_ui_ui_scale(uint64_t host);

static _Atomic uint64_t g_host = 0;
static _Atomic bool g_visible = true;
static _Atomic bool g_pending = false;

// For a program without a window: called on whichever thread wakes.
static void (*_Atomic g_hook)(void) = NULL;
void bl_hook(void (*f)(void)) { atomic_store(&g_hook, f); }

// One wake at a time is enough: the window looks at everything when it comes round.
void bl_wake(void) {
    void (*f)(void) = atomic_load(&g_hook);
    if (f) f();
    uint64_t h = atomic_load(&g_host);
    if (h && !atomic_exchange(&g_pending, true)) blood_ui_post_event(h, 0x5001, 0, 0, 0);
}
void bl_awake(void) { atomic_store(&g_pending, false); }
void bl_host(uint64_t host) { atomic_store(&g_host, host); }
// For tests with a window that lies where nobody sees it: it counts as seen while it is open.
int32_t bl_testing = 0;
int32_t bl_visible(void) { return atomic_load(&g_visible) || (bl_testing == 1); }

// ---- what the menus, the media keys and the folder panel say, for the window to fetch

typedef struct { int32_t what; double value; } Said;
#define EV_CAP 512
static Said g_said[EV_CAP];
static uint32_t g_head, g_tail;
static NSMutableArray<NSString *> *g_paths;

static NSMutableArray<NSString *> *g_thumb_q;
static NSMutableArray<NSString *> *g_pre_q;
static BOOL g_thumb_notified = NO;
static _Atomic uint64_t g_fetch_gen = 0;
static _Atomic uint64_t g_pre_seq = 0;

static void ensure_queues(void) {
    if (!g_thumb_q) g_thumb_q = [NSMutableArray array];
    if (!g_pre_q) g_pre_q = [NSMutableArray array];
}

static void say(int32_t what, double value) {
    if (g_tail - g_head < EV_CAP) g_said[g_tail++ % EV_CAP] = (Said){ what, value };
    bl_wake();
}
void bl_push_event_ext(int32_t what, double value) {
    dispatch_async(dispatch_get_main_queue(), ^{ say(what, value); });
}
void bl_push_thumb_ext(const char *msg, size_t len) {
    if (!msg || len == 0) return;
    NSString *s = [[NSString alloc] initWithBytes:msg length:len encoding:NSUTF8StringEncoding];
    if (!s) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        ensure_queues();
        if (g_thumb_q.count < 8192) [g_thumb_q addObject:s];
        if (!g_thumb_notified) {
            g_thumb_notified = YES;
            say(55, 0.0);
        }
    });
}
static void push_prefetch(NSString *msg) {
    if (!msg) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        ensure_queues();
        if (g_pre_q.count < 32) [g_pre_q addObject:msg];
        say(56, 0.0);
    });
}
uint64_t bl_thumb(uint8_t *out, uint64_t room) {
    ensure_queues();
    if (g_thumb_q.count == 0) {
        g_thumb_notified = NO;
        return 0;
    }
    const char *p = g_thumb_q[0].UTF8String;
    if (!p) { [g_thumb_q removeObjectAtIndex:0]; return 0; }
    uint64_t n = strlen(p);
    if (n > room) n = 0;
    if (n > 0) memcpy(out, p, n);
    [g_thumb_q removeObjectAtIndex:0];
    return n;
}
uint64_t bl_prefetched(uint8_t *out, uint64_t room) {
    ensure_queues();
    if (g_pre_q.count == 0) return 0;
    const char *p = g_pre_q[0].UTF8String;
    if (!p) { [g_pre_q removeObjectAtIndex:0]; return 0; }
    uint64_t n = strlen(p);
    if (n > room) n = 0;
    if (n > 0) memcpy(out, p, n);
    [g_pre_q removeObjectAtIndex:0];
    return n;
}
int32_t bl_next(double *value) {
    if (g_head == g_tail) return 0;
    Said s = g_said[g_head++ % EV_CAP];
    *value = s.value;
    return s.what;
}
uint64_t bl_path(uint8_t *out, uint64_t room) {
    if (g_paths.count == 0) return 0;
    const char *p = g_paths[0].UTF8String;
    if (!p) { [g_paths removeObjectAtIndex:0]; return 0; }
    uint64_t n = strlen(p);
    if (n > room) n = 0;
    memcpy(out, p, n);
    [g_paths removeObjectAtIndex:0];
    return n;
}

static NSString *str(const uint8_t *s, uint64_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }

// ---- the menu bar. Each item's tag is the number that `bl_next` answers; see `mac.blood`.

void bl_front(void);
@interface BlMenu : NSObject
@end
@implementation BlMenu
- (void)licences:(id)from {
    (void)from;
    NSURL *u = [NSBundle.mainBundle URLForResource:@"NOTICES" withExtension:@"txt"];
    if (u) [NSWorkspace.sharedWorkspace openURL:u];
}
- (void)pick:(NSMenuItem *)i {
    // What shows in the window brings it back.
    if (i.tag >= 20) bl_front();
    say((int32_t)i.tag, 0);
}
- (void)front:(id)sender { (void)sender; bl_front(); }
- (void)seen:(NSNotification *)n {
    NSWindow *w = n.object;
    atomic_store(&g_visible, (w.occlusionState & NSWindowOcclusionStateVisible) != 0);
    bl_wake();
}
@end
static BlMenu *g_menu;
static NSWindow *g_window;

static NSMenuItem *add(NSMenu *m, NSString *title, int tag, NSString *key, NSEventModifierFlags mods) {
    NSMenuItem *i = [m addItemWithTitle:title action:@selector(pick:) keyEquivalent:key];
    i.target = g_menu;
    i.tag = tag;
    if (key.length) i.keyEquivalentModifierMask = mods;
    return i;
}

static void build_menus(void) {
    NSMenu *bar = NSApp.mainMenu;
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    // The program's own menu gets its first lines; the toolkit made the rest.
    NSMenu *app = [bar itemAtIndex:0].submenu;
    NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"About bloodPlayer" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app insertItem:about atIndex:0];
    NSMenuItem *from = [[NSMenuItem alloc] initWithTitle:@"Licences" action:@selector(licences:) keyEquivalent:@""];
    from.target = g_menu;
    [app insertItem:from atIndex:1];
    [app insertItem:[NSMenuItem separatorItem] atIndex:2];
    NSMenuItem *set = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(pick:) keyEquivalent:@","];
    set.target = g_menu; set.tag = 20;
    [app insertItem:set atIndex:3];
    [app insertItem:[NSMenuItem separatorItem] atIndex:4];

    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    add(file, @"New Playlist", 21, @"n", cmd);
    add(file, @"Add Folder of Songs…", 22, @"o", cmd);
    NSMenuItem *fi = [[NSMenuItem alloc] init]; fi.submenu = file;
    [bar insertItem:fi atIndex:1];

    NSMenu *view = [bar itemAtIndex:3].submenu;
    [view insertItem:[NSMenuItem separatorItem] atIndex:0];
    int at = 0;
    struct { __unsafe_unretained NSString *t; int tag; } vs[] = { { @"Visualizer", 30 }, { @"Lyrics", 31 }, { @"Queue", 32 }, { @"Equalizer", 33 }, { @"Commands", 34 } };
    NSString *zoom[] = { @"Larger", @"Smaller", @"Usual Size" }, *keys[] = { @"+", @"-", @"0" };
    for (int k = 0; k < 3; k++) {
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:zoom[k] action:@selector(pick:) keyEquivalent:keys[k]];
        i.target = g_menu; i.tag = 36 + k;
        [view insertItem:i atIndex:k];
    }
    [view insertItem:[NSMenuItem separatorItem] atIndex:3];
    for (int k = 0; k < 5; k++) {
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:vs[k].t action:@selector(pick:) keyEquivalent:k == 4 ? @"k" : @""];
        i.target = g_menu; i.tag = vs[k].tag;
        [view insertItem:i atIndex:at++];
    }

    // Without the arrow keys beside them: the menu bar would take those from a field that is written in.
    NSMenu *play = [[NSMenu alloc] initWithTitle:@"Playback"];
    add(play, @"Play or Pause", 1, @"", 0);
    add(play, @"Next Song", 2, @"", 0);
    add(play, @"Previous Song", 3, @"", 0);
    [play addItem:[NSMenuItem separatorItem]];
    add(play, @"Louder", 7, @"", 0);
    add(play, @"Quieter", 8, @"", 0);
    [play addItem:[NSMenuItem separatorItem]];
    add(play, @"Shuffle", 9, @"", 0);
    add(play, @"Repeat", 10, @"", 0);
    add(play, @"Like This Song", 11, @"", 0);
    NSMenuItem *pi = [[NSMenuItem alloc] init]; pi.submenu = play;
    [bar insertItem:pi atIndex:4];

    NSMenu *win = [bar itemAtIndex:5].submenu;
    [win insertItem:[NSMenuItem separatorItem] atIndex:0];
    NSMenuItem *w = [[NSMenuItem alloc] initWithTitle:@"bloodPlayer" action:@selector(front:) keyEquivalent:@""];
    w.target = g_menu;
    [win insertItem:w atIndex:0];
}

// ---- Now Playing and the media keys

static void take_media_keys(void) {
    MPRemoteCommandCenter *c = MPRemoteCommandCenter.sharedCommandCenter;
    struct { __unsafe_unretained MPRemoteCommand *k; int what; } ks[] = { { c.togglePlayPauseCommand, 1 }, { c.nextTrackCommand, 2 }, { c.previousTrackCommand, 3 }, { c.playCommand, 4 }, { c.pauseCommand, 5 } };
    for (int i = 0; i < 5; i++) {
        int what = ks[i].what;
        [ks[i].k addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) { (void)e; say(what, 0); return MPRemoteCommandHandlerStatusSuccess; }];
    }
    [c.changePlaybackPositionCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
        say(6, ((MPChangePlaybackPositionCommandEvent *)e).positionTime);
        return MPRemoteCommandHandlerStatusSuccess;
    }];
}

void bl_media(void) { take_media_keys(); }

// ---- the other bloodPlayer: the app and the one inside Pi Roam. Whoever began last plays.

#define PLAYING "com.awesamarth.bloodplayer.playing"
static int g_token = NOTIFY_TOKEN_INVALID;
static void (*g_others)(void);

// This one plays now.
void bl_playing(void) {
    if (g_token == NOTIFY_TOKEN_INVALID && notify_register_check(PLAYING, &g_token) != NOTIFY_STATUS_OK) return;
    notify_set_state(g_token, (uint64_t)getpid());
    notify_post(PLAYING);
}
// `f` is called on the main queue when another one begins.
void bl_hear_others(void (*f)(void)) {
    static int t = NOTIFY_TOKEN_INVALID;
    g_others = f;
    if (t != NOTIFY_TOKEN_INVALID) return;
    notify_register_dispatch(PLAYING, &t, dispatch_get_main_queue(), ^(int which) {
        uint64_t who = 0;
        if (notify_get_state(which, &who) == NOTIFY_STATUS_OK && who && who != (uint64_t)getpid() && g_others) g_others();
    });
}
static void pause_for_others(void) { say(5, 0); }

static NSImage *g_art;
void bl_now(const uint8_t *name, uint64_t nn, const uint8_t *by, uint64_t bn, const uint8_t *album, uint64_t an, double length, double at, int32_t state) {
    @autoreleasepool {
        MPNowPlayingInfoCenter *c = MPNowPlayingInfoCenter.defaultCenter;
        if (state == 0) { c.nowPlayingInfo = nil; c.playbackState = MPNowPlayingPlaybackStateStopped; return; }
        NSMutableDictionary *d = [@{ MPMediaItemPropertyTitle: str(name, nn), MPMediaItemPropertyArtist: str(by, bn), MPMediaItemPropertyAlbumTitle: str(album, an),
            MPMediaItemPropertyPlaybackDuration: @(length), MPNowPlayingInfoPropertyElapsedPlaybackTime: @(at), MPNowPlayingInfoPropertyPlaybackRate: @(state == 1 ? 1.0 : 0.0) } mutableCopy];
        NSImage *art = g_art;
        if (art) d[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc] initWithBoundsSize:art.size requestHandler:^NSImage *(CGSize s) { (void)s; return art; }];
        c.nowPlayingInfo = d;
        c.playbackState = state == 1 ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
    }
}
void bl_art(const uint8_t *rgba, uint64_t n, uint32_t side) {
    @autoreleasepool {
        g_art = nil;
        if (n != (uint64_t)side * side * 4 || !side) return;
        NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:side * 4 bitsPerPixel:32];
        memcpy(r.bitmapData, rgba, n);
        g_art = [[NSImage alloc] initWithSize:NSMakeSize(side, side)];
        [g_art addRepresentation:r];
    }
}

// ---- the window

// Closing puts the window away and the music plays on; the Dock, the Window menu or opening the app again brings it back.
// The toolkit would end the program, so its delegates' answers are ours for these two. ⌘Q stays the toolkit's.
static BOOL put_away(id self, SEL _cmd, NSWindow *w) {
    (void)self; (void)_cmd;
    if (w.styleMask & NSWindowStyleMaskFullScreen) [w toggleFullScreen:nil];
    else {
        [w orderOut:nil];
        atomic_store(&g_visible, false);
        if (bl_testing) bl_testing = 2;
    }
    return NO;
}
static BOOL bring_back(id self, SEL _cmd, NSApplication *a, BOOL any) { (void)self; (void)_cmd; (void)a; (void)any; bl_front(); return NO; }

// The toolkit passes the right button on to its view and leaves it there. Here it goes the way of the left one, as the
// toolkit reads it: 4 is down, 5 is up, the place in sixteenths of a point, the button from bit 16 on.
static void right_button(NSView *v, NSEvent *e, uint64_t kind) {
    uint64_t h = atomic_load(&g_host);
    NSPoint p = [v convertPoint:e.locationInWindow fromView:nil];
    double k = 16.0 / fmax(blood_ui_ui_scale(h), 0.1);
    NSEventModifierFlags f = e.modifierFlags;
    uint64_t mods = (f & NSEventModifierFlagCommand ? 1 : 0) | (f & NSEventModifierFlagShift ? 2 : 0) | (f & NSEventModifierFlagOption ? 4 : 0) | (f & NSEventModifierFlagControl ? 8 : 0);
    blood_ui_post_event(h, kind, mods | 1u << 16, lround(p.x * k), lround(p.y * k));
}
static void right_down(NSView *v, SEL _cmd, NSEvent *e) { (void)_cmd; right_button(v, e, 4); }
static void right_up(NSView *v, SEL _cmd, NSEvent *e) { (void)_cmd; right_button(v, e, 5); }

static BOOL not_by_itself(id self, SEL _cmd) { (void)self; (void)_cmd; return NO; }

// The toolkit's window is there: names it, puts it where it was, and takes the menus and keys. `ready` answers 0 when
// another bloodPlayer runs already; that one is brought to the front.
// Before the window opens: two pictures of its size instead of three, each 14.7 MB on a screen of 2560 x 1440. The toolkit
// asks for three before we get to see the layer, and one that was made is never given back.
static void (*g_count)(id, SEL, NSUInteger);
static void two(id s, SEL c, NSUInteger n) { (void)n; g_count(s, c, 2); }
void bl_before(void) {
    if (!g_count) g_count = (void (*)(id, SEL, NSUInteger))method_setImplementation(class_getInstanceMethod(CAMetalLayer.class, @selector(setMaximumDrawableCount:)), (IMP)two);
}

// ---- while AppKit keeps the thread to itself
//
// As long as an edge of the window is pulled, or the window zooms, AppKit stays in a loop of its own, and ours would not
// come round until the button is up. So what starts such a loop waits until our round is over (`later`) and then runs on a
// stack of its own (`bl_follow`). At every new size, and sixty times a second in between, it steps back to our loop, which
// goes round once as always, draws, and lets AppKit go on where it was. To AppKit it looks like a call that returns.
#if __arm64__
static struct { void *ours, *its; bool there, busy; } g_aside;
static NSMutableArray<dispatch_block_t> *g_later;

// Leaves this stack, keeping its place in `*from`, and goes on where `to` was left.
__attribute__((naked, noinline)) static void cross(__unused void **from, __unused void *to) {
    __asm__("sub sp, sp, #160\n"
            "stp x19, x20, [sp]\n stp x21, x22, [sp, #16]\n stp x23, x24, [sp, #32]\n stp x25, x26, [sp, #48]\n"
            "stp x27, x28, [sp, #64]\n stp x29, x30, [sp, #80]\n"
            "stp d8, d9, [sp, #96]\n stp d10, d11, [sp, #112]\n stp d12, d13, [sp, #128]\n stp d14, d15, [sp, #144]\n"
            "mov x9, sp\n str x9, [x0]\n mov sp, x1\n"
            "ldp x19, x20, [sp]\n ldp x21, x22, [sp, #16]\n ldp x23, x24, [sp, #32]\n ldp x25, x26, [sp, #48]\n"
            "ldp x27, x28, [sp, #64]\n ldp x29, x30, [sp, #80]\n"
            "ldp d8, d9, [sp, #96]\n ldp d10, d11, [sp, #112]\n ldp d12, d13, [sp, #128]\n ldp d14, d15, [sp, #144]\n"
            "add sp, sp, #160\n ret");
}
static void aside(void) {
    for (;;) {
        @autoreleasepool {
            dispatch_block_t job = g_later.firstObject;
            [g_later removeObjectAtIndex:0];
            job();
        }
        g_aside.busy = g_aside.there = false;
        cross(&g_aside.its, g_aside.ours);
    }
}
// From within AppKit's loop: one round of ours.
static void round_now(void) {
    if (!g_aside.there) return;
    g_aside.there = false;
    cross(&g_aside.its, g_aside.ours);
}
static void later(dispatch_block_t job) { [g_later addObject:job]; bl_wake(); }
// Lets AppKit go on until it needs a round, or is done.
int32_t bl_follow(void) {
    static NSTimer *beat;
    if (!g_aside.busy) {
        if (g_later.count == 0) return 0;
        if (!g_aside.its) {
            size_t size = 8 << 20, guard = 16384;
            uint8_t *low = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
            if (low == MAP_FAILED) { dispatch_block_t job = g_later[0]; [g_later removeObjectAtIndex:0]; job(); return 1; }
            mprotect(low, guard, PROT_NONE);
            void **top = (void **)(low + size - 160);
            top[11] = (void *)aside; // x30: where it begins
            g_aside.its = top;
        }
        g_aside.busy = true;
        beat = [NSTimer timerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *t) { (void)t; round_now(); }];
        for (NSRunLoopMode m in @[NSRunLoopCommonModes, NSEventTrackingRunLoopMode]) [NSRunLoop.mainRunLoop addTimer:beat forMode:m];
    }
    g_aside.there = true;
    cross(&g_aside.ours, g_aside.its);
    if (!g_aside.busy) { [beat invalidate]; beat = nil; }
    return 1;
}
static bool ours_now(void) { return !g_aside.there; }
#else
static void round_now(void) {}
static void later(dispatch_block_t job) { job(); }
int32_t bl_follow(void) { return 0; }
static bool ours_now(void) { return false; }
#endif

// A press on what isn't ours, the window's edge or its three lights; and the pulls after it, as AppKit may keep the press
// back until it knows what becomes of it. When it comes to our view after all, the rest goes the usual way.
static bool g_pressed;
static void (*g_down)(id, SEL, NSEvent *);
static void our_press(NSView *v, SEL c, NSEvent *e) { g_pressed = false; g_down(v, c, e); }
static bool on_frame(NSEvent *e) {
    if (e.type == NSEventTypeLeftMouseDragged && g_pressed) return true;
    if (e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseUp) g_pressed = false;
    if (e.type != NSEventTypeLeftMouseDown || e.window != g_window || (g_window.styleMask & NSWindowStyleMaskFullScreen)) return false;
    NSPoint p = e.locationInWindow;
    NSView *all = g_window.contentView, *v = [all.superview hitTest:p];
    g_pressed = !NSPointInRect(p, NSInsetRect(all.bounds, 8, 8)) || (v && ![v isDescendantOf:all]);
    return g_pressed;
}
// The toolkit asks for the next event in the middle of our round. It gets none that AppKit would keep the thread for, and
// none while AppKit is only waiting for our round: those are AppKit's.
static NSEvent *(*g_next_event)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL);
static NSEvent *next_event(id app, SEL c, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL take) {
#if __arm64__
    if (ours_now() && take && [mode isEqual:NSDefaultRunLoopMode]) {
        if (g_aside.busy || g_later.count > 0) return nil;
        NSEvent *e = g_next_event(app, c, mask, until, mode, take);
        if (!e || !on_frame(e)) return e;
        later(^{ [NSApp sendEvent:e]; });
        return nil;
    }
#endif
    return g_next_event(app, c, mask, until, mode, take);
}
static void (*g_zoom)(id, SEL, id), (*g_full)(id, SEL, id);
static void zoom_later(NSWindow *w, SEL c, id from) { if (ours_now()) later(^{ g_zoom(w, c, from); }); else g_zoom(w, c, from); }
static void full_later(NSWindow *w, SEL c, id from) { if (ours_now()) later(^{ g_full(w, c, from); }); else g_full(w, c, from); }
static void line_look(void);
static void new_size(void) { line_look(); round_now(); }

// ---- pictures while an edge is pulled
//
// The window's layer makes its pictures anew for every size. Making them, and their first use on the GPU, held the thread up
// for longer than a fast screen takes from one picture to the next; and with two of them it waits until the screen gives one
// back. So as long as the pull lasts the toolkit draws on sheets of ours: as large as the screen, used in turn, of which a
// size takes the upper left part. The newest lies in a layer over the window's own until that one has drawn again.
@interface BlSheet : NSObject <CAMetalDrawable> {
@public IOSurfaceRef surface; size_t w, h; uint64_t used;
}
@property (nonatomic, strong) id<MTLTexture> texture;
@property (nonatomic, weak) CAMetalLayer *layer;
@end
static CALayer *g_sheet;
static NSMutableArray<BlSheet *> *g_sheets;
static bool g_live;
static int32_t bl_redraw;
static id (*g_picture)(id, SEL);

@implementation BlSheet
- (CFTimeInterval)presentedTime { return 0; }
- (NSUInteger)drawableID { return used; }
- (void)presentAtTime:(CFTimeInterval)t { (void)t; [self present]; }
- (void)presentAfterMinimumDuration:(CFTimeInterval)t { (void)t; [self present]; }
// For tests, which read it back: it isn't drawn on anew before they have.
- (void)addPresentedHandler:(MTLDrawablePresentedHandler)f {
    IOSurfaceIncrementUseCount(surface);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ f(self); IOSurfaceDecrementUseCount(self->surface); });
}
// Becomes visible together with the window's new size.
- (void)present {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!g_sheet) {
        g_sheet = [CALayer layer];
        g_sheet.opaque = YES;
        [_layer insertSublayer:g_sheet atIndex:0];
    }
    g_sheet.frame = _layer.bounds;
    g_sheet.contentsRect = CGRectMake(0, 0, (double)_texture.width / w, (double)_texture.height / h);
    g_sheet.contents = (__bridge id)surface;
    [CATransaction commit];
}
- (void)dealloc { if (surface) CFRelease(surface); }
@end

static id sheet_for(CAMetalLayer *l, size_t w, size_t h) {
    static uint64_t turn;
    if (!g_sheets) g_sheets = [NSMutableArray array];
    BlSheet *free_ = nil;
    for (int tries = 0; !free_; tries++) {
        for (BlSheet *s in g_sheets) if (s->w >= w && s->h >= h && !IOSurfaceIsInUse(s->surface) && g_sheet.contents != (__bridge id)s->surface && (!free_ || s->used < free_->used)) free_ = s;
        if (free_) break;
        // One shows, one waits for its turn, one is drawn on; the fourth is for a screen that is late.
        if (g_sheets.count < 4 || tries > 16) {
            NSSize room = [g_window convertRectToBacking:g_window.screen.frame].size;
            BlSheet *s = [[BlSheet alloc] init];
            s->w = MAX(w, (size_t)room.width); s->h = MAX(h, (size_t)room.height);
            size_t row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, s->w * 4);
            s->surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{ (id)kIOSurfaceWidth: @(s->w), (id)kIOSurfaceHeight: @(s->h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfaceBytesPerRow: @(row), (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA') });
            if (!s->surface) return nil;
            CFPropertyListRef colours = l.colorspace ? CGColorSpaceCopyPropertyList(l.colorspace) : NULL;
            if (colours) { IOSurfaceSetValue(s->surface, kIOSurfaceColorSpace, colours); CFRelease(colours); }
            if (g_sheets.count >= 4) [g_sheets removeObjectAtIndex:0];
            [g_sheets addObject:s];
            free_ = s;
        } else usleep(500);
    }
    if (free_.texture.width != w || free_.texture.height != h) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:l.pixelFormat width:w height:h mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget;
        d.storageMode = MTLStorageModeShared;
        free_.texture = [l.device newTextureWithDescriptor:d iosurface:free_->surface plane:0];
        if (!free_.texture) return nil;
    }
    free_->used = ++turn;
    free_.layer = l;
    return free_;
}
static id picture(CAMetalLayer *l, SEL c) {
    if (g_live && l.presentsWithTransaction && l.superlayer) {
        CGSize s = l.drawableSize;
        id d = sheet_for(l, (size_t)s.width, (size_t)s.height);
        if (d) return d;
    }
    // The window's own again: what lies over it goes once this one is there.
    if (g_sheet && !g_live && l == g_sheet.superlayer) {
        CALayer *old = g_sheet;
        g_sheet = nil;
        g_sheets = nil;
        dispatch_async(dispatch_get_main_queue(), ^{ [CATransaction begin]; [CATransaction setDisableActions:YES]; [old removeFromSuperlayer]; [CATransaction commit]; });
    }
    return g_picture(l, c);
}
static void live(bool on) {
    if (g_live == on) return;
    g_live = on;
    // One last time, on the window's own.
    if (!on) { bl_redraw = 1; new_size(); bl_wake(); }
}
// 1 while an edge is pulled; 2 once after it: the window is to be drawn again, on its own pictures.
int32_t bl_live(void) { if (bl_redraw) { bl_redraw = 0; return 2; } return g_live; }

static void follow_appkit(void) {
    #if __arm64__
    g_later = [NSMutableArray array];
    #endif
    g_next_event = (void *)method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(nextEventMatchingMask:untilDate:inMode:dequeue:)), (IMP)next_event);
    Class w = g_window.class;
    g_zoom = (void *)class_getMethodImplementation(w, @selector(performZoom:));
    g_full = (void *)class_getMethodImplementation(w, @selector(toggleFullScreen:));
    class_replaceMethod(w, @selector(performZoom:), (IMP)zoom_later, "v@:@");
    class_replaceMethod(w, @selector(toggleFullScreen:), (IMP)full_later, "v@:@");
    g_picture = (void *)method_setImplementation(class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable)), (IMP)picture);
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillStartLiveResizeNotification object:g_window queue:nil usingBlock:^(NSNotification *x) { (void)x; live(true); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidEndLiveResizeNotification object:g_window queue:nil usingBlock:^(NSNotification *x) { (void)x; live(false); }];
    for (NSNotificationName n in @[NSWindowDidResizeNotification, NSWindowDidChangeBackingPropertiesNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:g_window queue:nil usingBlock:^(NSNotification *x) { (void)x; new_size(); }];
}

// The size of what we draw on, in points, for a round that comes before the toolkit tells of it.
void bl_size(double *w, double *h) {
    NSSize s = g_window.contentView.bounds.size;
    *w = s.width; *h = s.height;
}

int32_t bl_setup(uint64_t host) {
    @autoreleasepool {
        atomic_store(&g_host, host);
        g_menu = [[BlMenu alloc] init];
        g_paths = [NSMutableArray array];
        for (NSWindow *w in NSApp.windows) if ((w.styleMask & NSWindowStyleMaskTitled) && ![w isKindOfClass:NSPanel.class]) g_window = w;  // it may not be on the screen yet
        if (!g_window) return 0;
        // The window moves only by the parts that say so (`bl_drag`): buttons may stand under its title bar.
        for (NSView *v in g_window.contentView.subviews) {
            class_addMethod(v.class, @selector(mouseDownCanMoveWindow), (IMP)not_by_itself, "c@:");
            if (![v.layer isKindOfClass:CAMetalLayer.class]) continue;
            g_down = (void *)class_getMethodImplementation(v.class, @selector(mouseDown:));
            class_replaceMethod(v.class, @selector(mouseDown:), (IMP)our_press, "v@:@");
            class_addMethod(v.class, @selector(rightMouseDown:), (IMP)right_down, "v@:@");
            class_addMethod(v.class, @selector(rightMouseUp:), (IMP)right_up, "v@:@");
        }
        g_window.minSize = NSMakeSize(960, 620);
        g_window.backgroundColor = [NSColor colorWithRed:10 / 255.0 green:7 / 255.0 blue:8 / 255.0 alpha:1];
        if (!bl_testing) {
            if (![g_window setFrameUsingName:@"bloodPlayer"]) [g_window center];
            [g_window setFrameAutosaveName:@"bloodPlayer"];
        }
        [NSNotificationCenter.defaultCenter addObserver:g_menu selector:@selector(seen:) name:NSWindowDidChangeOcclusionStateNotification object:g_window];
        class_replaceMethod([(NSObject *)g_window.delegate class], @selector(windowShouldClose:), (IMP)put_away, "c@:@");
        class_replaceMethod([(NSObject *)NSApp.delegate class], @selector(applicationShouldHandleReopen:hasVisibleWindows:), (IMP)bring_back, "c@:@c");
        // The two buttons on the side of a mouse: back and forward.
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskOtherMouseDown handler:^NSEvent *(NSEvent *e) {
            if (e.window != g_window || (e.buttonNumber != 3 && e.buttonNumber != 4)) return e;
            say(e.buttonNumber == 3 ? 42 : 43, 0);
            return nil;
        }];
        follow_appkit();
        build_menus();
        if (!bl_testing) { take_media_keys(); bl_hear_others(pause_for_others); }
        return 1;
    }
}

int32_t bl_alone(void) {
    @autoreleasepool {
        NSString *me = NSBundle.mainBundle.bundleIdentifier;
        if (!me) return 1;
        for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:me]) {
            if (a.processIdentifier != getpid()) { [a activateWithOptions:0]; return 0; }
        }
        return 1;
    }
}

void bl_lights(int32_t on) {
    for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) [g_window standardWindowButton:b].hidden = !on;
}
void bl_drag(int32_t twice) {
    if (!g_window) return;
    if (twice) { [g_window performZoom:nil]; return; }
    NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:g_window.mouseLocationOutsideOfEventStream modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:g_window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    if ((NSEvent.pressedMouseButtons & 1) != 0) later(^{ [g_window performWindowDragWithEvent:e]; });
}
void bl_fullscreen(void) { [g_window toggleFullScreen:nil]; }
void bl_hide_pointer(void) { [NSCursor setHiddenUntilMouseMoves:YES]; }
void bl_front(void) {
    if (g_window.miniaturized) [g_window deminiaturize:nil];
    [g_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    atomic_store(&g_visible, true);
    if (bl_testing) bl_testing = 1;
    bl_wake();
}

void bl_copy(const uint8_t *s, uint64_t n) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:str(s, n) forType:NSPasteboardTypeString];
}
uint64_t bl_paste(uint8_t *out, uint64_t cap) {
    if (!out || cap == 0) return 0;
    NSString *s = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!s || s.length == 0) return 0;
    const char *u = s.UTF8String;
    if (!u) return 0;
    uint64_t n = strlen(u);
    if (n > cap) n = cap;
    memcpy(out, u, (size_t)n);
    return n;
}
int32_t bl_still(void) { return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

int32_t bl_pid(void) { return getpid(); }

// The last steps on the way to a song, and when: any thread may tell one.
static NSMutableArray *g_steps;
void bl_step(const uint8_t *s, uint64_t n) {
    @autoreleasepool {
        NSString *what = [str(s, n) stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"+ "]];
        NSRange colon = [what rangeOfString:@" ms: "];
        if (colon.length) what = [what substringFromIndex:NSMaxRange(colon)];
        @synchronized (NSCharacterSet.class) {
            if (!g_steps) g_steps = [NSMutableArray array];
            if (g_steps.count >= 40) [g_steps removeObjectAtIndex:0];
            [g_steps addObject:@[@(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9), what]];
        }
    }
}
static uint32_t device_word(AudioObjectID d, AudioObjectPropertySelector what) {
    AudioObjectPropertyAddress a = { what, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    uint32_t v = 0, size = sizeof v;
    return AudioObjectGetPropertyData(d, &a, 0, NULL, &size, &v) == noErr ? v : 0;
}
// Only what helps: no names, no account, no songs.
void bl_details(const uint8_t *why, uint64_t n) {
    NSMutableString *t = [NSMutableString stringWithFormat:@"bloodPlayer %@, macOS %@\n%@\n", NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"], NSProcessInfo.processInfo.operatingSystemVersionString, str(why, n)];
    AudioObjectID d = device_word(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice);
    uint32_t kind = CFSwapInt32HostToBig(device_word(d, kAudioDevicePropertyTransportType));
    AudioObjectPropertyAddress a = { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    double rate = 0; uint32_t size = sizeof rate;
    AudioObjectGetPropertyData(d, &a, 0, NULL, &size, &rate);
    [t appendFormat:@"Sound output: %.4s, %.0f Hz\nSteps, in seconds before now:\n", d ? (const char *)&kind : "none", rate];
    double now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
    @synchronized (NSCharacterSet.class) { for (NSArray *s in g_steps) [t appendFormat:@"%8.1f  %@\n", now - [s[0] doubleValue], s[1]]; }
    bl_copy((const uint8_t *)t.UTF8String, [t lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
}
void bl_reveal(const uint8_t *s, uint64_t n) { [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:str(s, n)] ]]; }
void bl_browse(const uint8_t *s, uint64_t n) {
    NSURL *u = [NSURL URLWithString:str(s, n)];
    if (u && [u.scheme isEqual:@"https"]) dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:u]; });
}
void bl_folder(void) {
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = YES; p.canChooseFiles = NO; p.allowsMultipleSelection = YES;
    p.prompt = @"Add"; p.message = @"Choose folders with songs";
    [p beginSheetModalForWindow:g_window completionHandler:^(NSModalResponse r) {
        if (r == NSModalResponseOK) for (NSURL *u in p.URLs) { [g_paths addObject:u.path]; say(40, 0); }
    }];
}

// ---- yt-dlp streaming, downloading, and installation (native macOS NSTask + GCD)

static NSString *bl_app_support_dir(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    return [home stringByAppendingPathComponent:@"Library/Application Support/bloodPlayer"];
}

static NSString *bl_app_cache_dir(void) {
    NSString *home = NSHomeDirectory() ?: @"/tmp";
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Caches/bloodPlayer/streams"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *bl_app_bin_dir(void) {
    return [bl_app_support_dir() stringByAppendingPathComponent:@"bin"];
}

static BOOL bl_is_playlist_url(NSString *u) {
    NSString *l = u.lowercaseString;
    return [l containsString:@"list="] ||
           [l containsString:@"/playlist"] ||
           [l containsString:@"/playlists/"] ||
           [l containsString:@"/sets/"] ||
           [l containsString:@"/album/"];
}

static BOOL bl_needs_cookies(NSString *errText) {
    if (!errText || errText.length == 0) return NO;
    NSString *l = errText.lowercaseString;
    return [l containsString:@"age-restricted"] ||
           [l containsString:@"confirm your age"] ||
           [l containsString:@"private video"] ||
           [l containsString:@"sign in"] ||
           [l containsString:@"--cookies"];
}

static BOOL bl_file_nonempty(NSString *path) {
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    return a && [a fileSize] > 0;
}

static BOOL bl_is_image_ext(NSString *fn) {
    NSString *l = fn.lowercaseString;
    return [l hasSuffix:@".jpg"] || [l hasSuffix:@".jpeg"] || [l hasSuffix:@".png"] || [l hasSuffix:@".webp"];
}

static NSString *bl_find_tool(NSString *name) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = NSHomeDirectory() ?: @"";
    NSArray<NSString *> *candidates = @[
        [bl_app_bin_dir() stringByAppendingPathComponent:name],
        [@"/opt/homebrew/bin" stringByAppendingPathComponent:name],
        [@"/usr/local/bin" stringByAppendingPathComponent:name],
        [home stringByAppendingPathComponent:[@".local/bin" stringByAppendingPathComponent:name]],
        [@"/usr/bin" stringByAppendingPathComponent:name],
    ];
    for (NSString *p in candidates) {
        if ([fm isExecutableFileAtPath:p]) return p;
    }
    const char *env_path = getenv("PATH");
    if (env_path) {
        NSString *ps = [NSString stringWithUTF8String:env_path];
        for (NSString *dir in [ps componentsSeparatedByString:@":"]) {
            if (dir.length == 0) continue;
            NSString *full = [dir stringByAppendingPathComponent:name];
            if ([fm isExecutableFileAtPath:full]) return full;
        }
    }
    return nil;
}

static void bl_yt_log(NSString *filename, NSString *text) {
    if (!text || text.length == 0) return;
    NSString *support = bl_app_support_dir();
    [[NSFileManager defaultManager] createDirectoryAtPath:support withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [support stringByAppendingPathComponent:filename];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (data) [data writeToFile:path atomically:YES];
}

static void bl_yt_log_append(NSString *filename, NSString *text) {
    if (!text || text.length == 0) return;
    NSString *support = bl_app_support_dir();
    [[NSFileManager defaultManager] createDirectoryAtPath:support withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [support stringByAppendingPathComponent:filename];
    NSData *data = [[text stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:data];
        [fh closeFile];
    } else {
        [data writeToFile:path atomically:YES];
    }
}

static int bl_run_task(NSString *launchPath, NSArray<NSString *> *args, NSData **outStdout, NSData **outStderr) {
    @try {
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:launchPath];
        task.arguments = args;

        NSPipe *outPipe = outStdout ? [NSPipe pipe] : nil;
        NSPipe *errPipe = outStderr ? [NSPipe pipe] : nil;
        if (outPipe) task.standardOutput = outPipe;
        else task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        if (errPipe) task.standardError = errPipe;
        else task.standardError = [NSFileHandle fileHandleWithNullDevice];

        NSError *err = nil;
        if (![task launchAndReturnError:&err]) return -1;

        NSData *stdoutData = outPipe ? [[outPipe fileHandleForReading] readDataToEndOfFile] : nil;
        NSData *stderrData = errPipe ? [[errPipe fileHandleForReading] readDataToEndOfFile] : nil;
        [task waitUntilExit];
        if (outStdout) *outStdout = stdoutData;
        if (outStderr) *outStderr = stderrData;
        return task.terminationStatus;
    } @catch (NSException *ex) {
        (void)ex;
        return -1;
    }
}

static int bl_run_task_with_cookies(NSString *ytdlp, NSArray<NSString *> *baseArgs, NSData **outStdout, NSData **outStderr) {
    NSData *outData = nil, *errData = nil;
    int rc = bl_run_task(ytdlp, baseArgs, &outData, &errData);
    NSString *errStr = errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @"";
    if (rc != 0 && bl_needs_cookies(errStr)) {
        NSString *cookieFile = [bl_app_support_dir() stringByAppendingPathComponent:@"cookies.txt"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:cookieFile]) {
            NSMutableArray<NSString *> *a = [NSMutableArray arrayWithObjects:@"--cookies", cookieFile, nil];
            [a addObjectsFromArray:baseArgs];
            rc = bl_run_task(ytdlp, a, &outData, &errData);
        } else {
            for (NSString *browser in @[@"safari", @"firefox", @"chrome"]) {
                NSMutableArray<NSString *> *a = [NSMutableArray arrayWithObjects:@"--cookies-from-browser", browser, nil];
                [a addObjectsFromArray:baseArgs];
                rc = bl_run_task(ytdlp, a, &outData, &errData);
                if (rc == 0) break;
            }
        }
    }
    if (outStdout) *outStdout = outData;
    if (outStderr) *outStderr = errData;
    return rc;
}

static void bl_spawn_pl_thumbs(NSString *tsvPath, NSString *cacheDir, uint64_t gen) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *raw = [NSString stringWithContentsOfFile:tsvPath encoding:NSUTF8StringEncoding error:nil];
            if (!raw || raw.length == 0) return;
            NSMutableArray<NSArray<NSString *> *> *items = [NSMutableArray array];
            for (NSString *line in [raw componentsSeparatedByString:@"\n"]) {
                if (items.count >= 200) break;
                NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                if (t.length == 0) continue;
                NSArray<NSString *> *cols = [t componentsSeparatedByString:@"\t"];
                if (cols.count >= 5 && cols[3].length > 0 && [cols[4] hasPrefix:@"https://"]) {
                    [items addObject:@[cols[3], cols[4]]];
                }
            }
            if (items.count == 0) return;
            dispatch_semaphore_t sem = dispatch_semaphore_create(6);
            NSUInteger idx = 0;
            for (NSArray<NSString *> *pair in items) {
                NSUInteger i = idx++;
                if (atomic_load(&g_fetch_gen) != gen) break;
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    @autoreleasepool {
                        if (atomic_load(&g_fetch_gen) == gen) {
                            NSString *dst = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"pl_%llu_%lu.jpg", (unsigned long long)gen, (unsigned long)i]];
                            NSData *errData = nil;
                            int rc = bl_run_task(@"/usr/bin/curl", @[@"-fsSL", @"--connect-timeout", @"8", @"--max-time", @"20", @"-o", dst, pair[1]], nil, &errData);
                            (void)errData;
                            if (rc == 0 && bl_file_nonempty(dst) && atomic_load(&g_fetch_gen) == gen) {
                                NSString *msg = [NSString stringWithFormat:@"%@\nfile:%@", pair[0], dst];
                                const char *u = msg.UTF8String;
                                if (u) bl_push_thumb_ext(u, strlen(u));
                            } else {
                                [[NSFileManager defaultManager] removeItemAtPath:dst error:nil];
                            }
                        }
                    }
                    dispatch_semaphore_signal(sem);
                });
            }
        }
    });
}

void bl_yt_prefetch(const uint8_t *url, uint64_t un) {
    if (!url || un == 0) return;
    NSString *link = str(url, un);
    uint64_t gen = atomic_load(&g_fetch_gen);
    uint64_t seq = atomic_fetch_add(&g_pre_seq, 1) + 1;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            if (atomic_load(&g_fetch_gen) != gen) return;
            NSString *ytdlp = bl_find_tool(@"yt-dlp");
            if (!ytdlp) return;
            NSString *cacheDir = bl_app_cache_dir();
            NSString *tpl = [NSString stringWithFormat:@"pre_%llu_%llu.%%(ext)s", (unsigned long long)gen, (unsigned long long)seq];
            NSArray<NSString *> *args = @[
                @"--no-playlist", @"--no-warnings", @"--no-part", @"--concurrent-fragments", @"4",
                @"--encoding", @"utf-8",
                @"-f", @"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio",
                @"-o", tpl,
                @"-P", cacheDir,
                @"--print", @"after_move:filepath",
                @"--no-simulate",
                @"--", link
            ];
            NSData *outData = nil, *errData = nil;
            int rc = bl_run_task_with_cookies(ytdlp, args, &outData, &errData);
            if (atomic_load(&g_fetch_gen) != gen) return;
            NSString *outStr = outData ? ([[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"") : @"";
            NSString *errStr = errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @"";
            if (rc != 0) {
                bl_yt_log_append(@"yt_fetch.log", [NSString stringWithFormat:@"[prefetch] rc=%d url=%@\n%@", rc, link, errStr]);
                return;
            }
            NSString *path = [[outStr stringByReplacingOccurrencesOfString:@"\r" withString:@""]
                stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            NSArray<NSString *> *lines = [path componentsSeparatedByString:@"\n"];
            NSString *last = lines.lastObject;
            if (last && bl_file_nonempty(last)) {
                push_prefetch([NSString stringWithFormat:@"%@\nfile:%@", link, last]);
            }
        }
    });
}

void bl_yt_fetch(const uint8_t *url, uint64_t un, const uint8_t *dir, uint64_t dn, int32_t save) {
    if (!url || un == 0) return;
    NSString *link = str(url, un);
    NSString *wantDir = (dir && dn > 0) ? str(dir, dn) : @"";
    BOOL doSave = (save != 0);
    BOOL isPlaylist = bl_is_playlist_url(link);
    uint64_t myGen = doSave ? 0 : (atomic_fetch_add(&g_fetch_gen, 1) + 1);

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSString *ytdlp = bl_find_tool(@"yt-dlp");
            if (!ytdlp) {
                int ev = doSave ? 51 : (isPlaylist ? 54 : 52);
                dispatch_async(dispatch_get_main_queue(), ^{ say(ev, 2.0); });
                return;
            }
            NSFileManager *fm = [NSFileManager defaultManager];

            if (!doSave && isPlaylist) {
                NSString *cacheDir = bl_app_cache_dir();
                NSString *tmpTsv = [cacheDir stringByAppendingPathComponent:@"playlist.tmp"];
                NSString *dstTsv = [cacheDir stringByAppendingPathComponent:@"playlist.tsv"];
                [fm removeItemAtPath:tmpTsv error:nil];

                NSArray<NSString *> *args = @[
                    @"--flat-playlist", @"--no-warnings", @"--encoding", @"utf-8",
                    @"--print", @"%(title)s\t%(uploader,channel)s\t%(duration)s\t%(url,webpage_url)s\t%(thumbnails.0.url,thumbnail)s",
                    @"--", link
                ];
                NSData *outData = nil, *errData = nil;
                int rc = bl_run_task_with_cookies(ytdlp, args, &outData, &errData);
                if (atomic_load(&g_fetch_gen) != myGen) return;

                if (rc == 0 && outData && outData.length > 0) {
                    [outData writeToFile:tmpTsv atomically:YES];
                    [fm removeItemAtPath:dstTsv error:nil];
                    if ([fm moveItemAtPath:tmpTsv toPath:dstTsv error:nil] && bl_file_nonempty(dstTsv)) {
                        // Clean old pl_* and pre_* only AFTER the new playlist loaded successfully.
                        for (NSString *fn in ([fm contentsOfDirectoryAtPath:cacheDir error:nil] ?: @[])) {
                            if (([fn hasPrefix:@"pl_"] || [fn hasPrefix:@"pre_"]) &&
                                ![fn hasPrefix:[NSString stringWithFormat:@"pl_%llu_", (unsigned long long)myGen]]) {
                                [fm removeItemAtPath:[cacheDir stringByAppendingPathComponent:fn] error:nil];
                            }
                        }
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [g_paths addObject:dstTsv];
                            say(54, 0.0);
                        });
                        bl_spawn_pl_thumbs(dstTsv, cacheDir, myGen);
                        return;
                    }
                }
                NSString *errStr = errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @"";
                bl_yt_log(@"yt_fetch.log", [NSString stringWithFormat:@"[playlist] rc=%d\n%@", rc, errStr]);
                [fm removeItemAtPath:tmpTsv error:nil];
                dispatch_async(dispatch_get_main_queue(), ^{ say(54, 1.0); });
                return;
            }

            if (!doSave) {
                NSString *cacheDir = bl_app_cache_dir();
                NSString *keepPrefix = [NSString stringWithFormat:@"stream_%llu.", (unsigned long long)myGen];
                for (NSString *fn in ([fm contentsOfDirectoryAtPath:cacheDir error:nil] ?: @[])) {
                    if ([fn hasPrefix:@"stream"] && ![fn hasPrefix:keepPrefix]) {
                        [fm removeItemAtPath:[cacheDir stringByAppendingPathComponent:fn] error:nil];
                    }
                }

                NSString *ffmpeg = bl_find_tool(@"ffmpeg");
                NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObjects:
                    @"--no-playlist", @"--no-warnings", @"--no-part", @"--concurrent-fragments", @"4",
                    @"--encoding", @"utf-8",
                    @"-f", @"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio",
                    @"--write-thumbnail", nil];
                if (ffmpeg) {
                    [args addObjectsFromArray:@[
                        @"--ffmpeg-location", [ffmpeg stringByDeletingLastPathComponent],
                        @"--convert-thumbnails", @"jpg"
                    ]];
                }
                NSString *tpl = [NSString stringWithFormat:@"stream_%llu.%%(ext)s", (unsigned long long)myGen];
                [args addObjectsFromArray:@[
                    @"-o", tpl,
                    @"-P", cacheDir,
                    @"--print", @"%(title)s",
                    @"--print", @"%(artist,uploader)s",
                    @"--print", @"%(duration)s",
                    @"--print", @"after_move:filepath",
                    @"--no-simulate",
                    @"--", link
                ]];

                NSData *outData = nil, *errData = nil;
                int rc = bl_run_task_with_cookies(ytdlp, args, &outData, &errData);
                if (atomic_load(&g_fetch_gen) != myGen) return;

                NSString *outStr = outData ? ([[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"") : @"";
                NSString *errStr = errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @"";
                if (errStr.length > 0 || rc != 0) {
                    bl_yt_log(@"yt_fetch.log", [NSString stringWithFormat:@"[stream] gen=%llu rc=%d stdout_bytes=%lu\n%@\n%@",
                        (unsigned long long)myGen, rc, (unsigned long)outData.length, outStr, errStr]);
                }
                outStr = [outStr stringByReplacingOccurrencesOfString:@"\r" withString:@""];
                outStr = [outStr stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
                NSArray<NSString *> *lines = [outStr componentsSeparatedByString:@"\n"];

                NSString *filePath = nil;
                if (lines.count >= 4 && bl_file_nonempty(lines.lastObject)) {
                    filePath = lines.lastObject;
                } else {
                    for (NSString *fn in ([fm contentsOfDirectoryAtPath:cacheDir error:nil] ?: @[])) {
                        if ([fn hasPrefix:keepPrefix] && ![fn hasSuffix:@".part"] && ![fn hasSuffix:@".ytdl"] && !bl_is_image_ext(fn)) {
                            NSString *cand = [cacheDir stringByAppendingPathComponent:fn];
                            if (bl_file_nonempty(cand)) { filePath = cand; break; }
                        }
                    }
                }
                NSString *thumbPath = nil;
                for (NSString *fn in ([fm contentsOfDirectoryAtPath:cacheDir error:nil] ?: @[])) {
                    if ([fn hasPrefix:keepPrefix] && bl_is_image_ext(fn)) {
                        NSString *cand = [cacheDir stringByAppendingPathComponent:fn];
                        if (bl_file_nonempty(cand)) { thumbPath = cand; break; }
                    }
                }

                if (rc == 0 && filePath) {
                    NSString *title = lines.count >= 1 ? lines[0] : @"Поток";
                    NSString *artist = lines.count >= 2 ? lines[1] : @"";
                    NSString *dur = lines.count >= 3 ? lines[2] : @"0";
                    NSString *payload = thumbPath
                        ? [NSString stringWithFormat:@"%@\n%@\n%@\nfile:%@\nfile:%@", title, artist, dur, filePath, thumbPath]
                        : [NSString stringWithFormat:@"%@\n%@\n%@\nfile:%@", title, artist, dur, filePath];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [g_paths addObject:payload];
                        say(52, 0.0);
                    });
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{ say(52, 1.0); });
                }
                return;
            }

            NSString *outDir = wantDir.length > 0 ? wantDir : [NSHomeDirectory() stringByAppendingPathComponent:@"Music/bloodPlayer"];
            [fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];

            NSString *ffmpeg = bl_find_tool(@"ffmpeg");
            NSMutableArray<NSString *> *args = [NSMutableArray array];
            if (!isPlaylist) [args addObject:@"--no-playlist"];
            [args addObjectsFromArray:@[@"--no-warnings", @"--no-part", @"--concurrent-fragments", @"4"]];
            if (ffmpeg) {
                [args addObjectsFromArray:@[
                    @"--ffmpeg-location", [ffmpeg stringByDeletingLastPathComponent],
                    @"-x", @"--audio-format", @"mp3", @"--audio-quality", @"0",
                    @"--embed-thumbnail", @"--add-metadata"
                ]];
            } else {
                [args addObjectsFromArray:@[@"-f", @"bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio"]];
            }
            NSString *tpl = isPlaylist
                ? @"%(playlist_title&{}/|)s%(artist,uploader)s - %(title)s.%(ext)s"
                : @"%(artist,uploader)s - %(title)s.%(ext)s";
            [args addObjectsFromArray:@[@"-o", tpl, @"-P", outDir, @"--", link]];

            NSData *outData = nil, *errData = nil;
            int rc = bl_run_task_with_cookies(ytdlp, args, &outData, &errData);
            NSString *logText = [NSString stringWithFormat:@"[save] pl=%d have_ff=%d rc=%d\n%@\n%@",
                isPlaylist, ffmpeg != nil, rc,
                outData ? ([[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] ?: @"") : @"",
                errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @""];
            if (rc != 0) bl_yt_log(@"yt_fetch.log", logText);

            if (rc == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [g_paths addObject:outDir];
                    say(51, 0.0);
                });
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{ say(51, 1.0); });
            }
        }
    });
}

void bl_yt_install(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSString *binDir = bl_app_bin_dir();
            [fm createDirectoryAtPath:binDir withIntermediateDirectories:YES attributes:nil error:nil];

            NSString *tmpPath = [binDir stringByAppendingPathComponent:@"yt-dlp.tmp"];
            NSString *dstPath = [binDir stringByAppendingPathComponent:@"yt-dlp"];
            NSString *dlUrl = @"https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos";

            NSMutableString *log = [NSMutableString string];

            // 1. Direct download via built-in /usr/bin/curl
            NSData *errData = nil;
            int rc = bl_run_task(@"/usr/bin/curl", @[
                @"-fsSL", @"--connect-timeout", @"15", @"--max-time", @"180", @"--retry", @"2",
                @"-o", tmpPath, dlUrl
            ], nil, &errData);
            [log appendFormat:@"curl: exit=%d %@\n", rc, errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @""];

            if (rc == 0 && [fm fileExistsAtPath:tmpPath]) {
                [fm removeItemAtPath:dstPath error:nil];
                NSError *mvErr = nil;
                if ([fm moveItemAtPath:tmpPath toPath:dstPath error:&mvErr]) {
                    [fm setAttributes:@{ NSFilePosixPermissions: @(0755) } ofItemAtPath:dstPath error:nil];
                    bl_run_task(@"/usr/bin/xattr", @[@"-d", @"com.apple.quarantine", dstPath], nil, nil);
                    dispatch_async(dispatch_get_main_queue(), ^{ say(53, 0.0); });
                    return;
                }
                [log appendFormat:@"move: %@\n", mvErr.localizedDescription ?: @"failed"];
            }
            [fm removeItemAtPath:tmpPath error:nil];

            // 2. Fallback: Homebrew (Apple Silicon or Intel)
            NSString *brew = [fm isExecutableFileAtPath:@"/opt/homebrew/bin/brew"] ? @"/opt/homebrew/bin/brew"
                           : [fm isExecutableFileAtPath:@"/usr/local/bin/brew"] ? @"/usr/local/bin/brew" : nil;
            if (brew) {
                errData = nil;
                int brc = bl_run_task(brew, @[@"install", @"yt-dlp"], nil, &errData);
                [log appendFormat:@"brew: exit=%d %@\n", brc, errData ? ([[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] ?: @"") : @""];
                if (brc == 0 || bl_find_tool(@"yt-dlp") != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{ say(53, 0.0); });
                    return;
                }
            }

            bl_yt_log(@"yt_install.log", log);
            dispatch_async(dispatch_get_main_queue(), ^{ say(53, 1.0); });
        }
    });
}

// While something plays, macOS must not put the player to sleep.
static id<NSObject> g_busy;
void bl_busy(int32_t on) {
    if (on && !g_busy) g_busy = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"Playing music"];
    if (!on && g_busy) { [NSProcessInfo.processInfo endActivity:g_busy]; g_busy = nil; }
}

// ---- the song's place while it plays
//
// The window's picture is drawn and sent whole, whatever moved in it, and while that goes on macOS keeps 50 to 90 MB of the
// GPU's memory for us. So the two things that move by themselves, the line and the clock, lie above it in layers of their
// own, and a timer here moves them. The window is only drawn when something else changes.

static struct { CALayer *all, *on, *knob, *time; CAGradientLayer *fade; CTFontRef font; dispatch_source_t timer; double at, total, zoom, wake; uint64_t since; int32_t what; long shown; } g_line;

static double lin(double c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }
static double unlin(double c) { return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055; }
static CGColorRef rgb(uint32_t c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:(c >> 8 & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1].CGColor; }

// `text` right-aligned, as the window draws it: grey edges, mixed as light over the bar's colour.
static CGImageRef clock_picture(NSString *text, double size, size_t w, size_t h, double base) {
    static uint8_t mix[256][4];
    static bool made;
    if (!made) {
        made = true;
        const double fg[3] = { 0x8b, 0x7f, 0x81 }, bg[3] = { 0x0e, 0x0a, 0x0b };
        for (int a = 0; a < 256; a++) for (int k = 0; k < 3; k++) mix[a][k] = (uint8_t)lround(255 * unlin(lin(bg[k] / 255) + (lin(fg[k] / 255) - lin(bg[k] / 255)) * a / 255.0));
    }
    uint8_t *grey = calloc(w, h);
    CGColorSpaceRef g = CGColorSpaceCreateDeviceGray();
    CGContextRef c = CGBitmapContextCreate(grey, w, h, 8, w, g, kCGImageAlphaNone);
    CGColorSpaceRelease(g);
    CTFontRef f = CTFontCreateCopyWithAttributes(g_line.font, size, NULL, NULL);
    CGContextSetShouldSmoothFonts(c, false);
    CGContextSetAllowsFontSubpixelPositioning(c, true);
    CGContextSetShouldSubpixelPositionFonts(c, true);
    NSDictionary *how = @{ (id)kCTFontAttributeName: (__bridge id)f, (id)kCTForegroundColorAttributeName: (__bridge id)CGColorGetConstantColor(kCGColorWhite) };
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:how]);
    CGContextSetTextPosition(c, (double)w - CTLineGetTypographicBounds(line, NULL, NULL, NULL), base);
    CTLineDraw(line, c);
    CFRelease(line);
    CFRelease(f);
    CGContextRelease(c);
    NSMutableData *d = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *out = d.mutableBytes;
    for (size_t i = 0; i < w * h; i++) memcpy(out + 4 * i, mix[grey[i]], 4);
    free(grey);
    CGDataProviderRef p = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef made_ = CGImageCreate(w, h, 8, 32, w * 4, s, kCGImageAlphaNoneSkipLast, p, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(s);
    CGDataProviderRelease(p);
    return made_;
}

static void line_look(void) {
    double passed = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - g_line.since) / 1e6;
    if (g_line.wake > 0 && passed >= g_line.wake) { g_line.wake = 0; bl_wake(); }
    if (!g_line.all || !g_line.what || !bl_visible()) return;
    @autoreleasepool {
        double at = MIN(g_line.at + passed, g_line.total), z = g_line.zoom, W = g_line.all.superlayer.bounds.size.width, k = g_line.all.superlayer.contentsScale;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        g_line.all.frame = g_line.all.superlayer.bounds;
        // On the pixels where the window puts them: it counts from above, and rounds.
        double H = g_line.all.bounds.size.height;
        double (^up)(double, double) = ^(double from_top, double high) { return H - (ceil((H - 94 * z + from_top * z) * k - 0.5) + round(high * z * k)) / k; };
        double x = g_line.total > 0 ? W * at / g_line.total : 0, r = round(7 * z * k) / k;
        g_line.on.hidden = !(g_line.what & 1);
        g_line.knob.hidden = g_line.on.hidden;
        g_line.on.frame = CGRectMake(0, up(6.5, 3), round(x * k) / k, round(3 * z * k) / k);
        g_line.fade.frame = g_line.on.bounds;
        g_line.knob.frame = CGRectMake(MIN(MAX(x - r / 2, 0), W - r), up(4.5, 7), r, r);
        g_line.knob.cornerRadius = r / 2;
        g_line.time.hidden = !(g_line.what & 2);
        size_t w = (size_t)lround(116 * z * k), h = (size_t)lround(21 * z * k);
        g_line.time.frame = CGRectMake(round((W - 432 * z) * k) / k, up(42.5, 21), w / k, h / k);
        long now = (long)(at / 1000) * 100000 + (long)(g_line.total / 1000);
        if ((g_line.what & 2) && now != g_line.shown) {
            g_line.shown = now;
            long s = (long)(at / 1000), t = (long)(g_line.total / 1000);
            NSString *(^say_)(long) = ^(long n) { return n >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", n / 3600, n / 60 % 60, n % 60] : [NSString stringWithFormat:@"%ld:%02ld", n / 60, n % 60]; };
            CGImageRef i = clock_picture([NSString stringWithFormat:@"%@ / %@", say_(s), say_(t)], 14 * z * k, w, h, round(5 * z * k));
            g_line.time.contentsScale = k;
            g_line.time.contents = (__bridge id)i;
            CGImageRelease(i);
        }
        [CATransaction commit];
    }
}

// What the layers show: 1 the line, 2 the clock, 0 nothing. In `wake` ms the window wants to be asked again.
void bl_line(int32_t what, double at, double total, double wake, double zoom, const uint8_t *font, uint64_t n) {
    if (!g_line.all) {
        if (!what) return;
        CALayer *home = nil;
        for (NSView *v in g_window.contentView.subviews) if (!home && [v.layer isKindOfClass:CAMetalLayer.class]) home = v.layer;
        CGDataProviderRef p = CGDataProviderCreateWithFilename(str(font, n).fileSystemRepresentation);
        CGFontRef file = p ? CGFontCreateWithDataProvider(p) : NULL;
        CGDataProviderRelease(p);
        CTFontDescriptorRef like = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{ (id)kCTFontFeatureSettingsAttribute: @[@{ (id)kCTFontOpenTypeFeatureTag: @"tnum", (id)kCTFontOpenTypeFeatureValue: @1 }] });
        g_line.font = file ? CTFontCreateWithGraphicsFont(file, 14, NULL, like) : CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 14, NULL);
        CFRelease(like);
        CGFontRelease(file);
        g_line.all = [CALayer layer]; g_line.on = [CALayer layer]; g_line.knob = [CALayer layer]; g_line.time = [CALayer layer]; g_line.fade = [CAGradientLayer layer];
        // Mixed as light, as the window does.
        NSMutableArray *mix = [NSMutableArray array];
        const double a[3] = { 0x5e, 0x07, 0x16 }, b[3] = { 0xff, 0x35, 0x50 };
        for (int i = 0; i <= 16; i++) {
            uint32_t c = 0;
            for (int q = 0; q < 3; q++) c = c << 8 | (uint32_t)lround(255 * unlin(lin(a[q] / 255) + (lin(b[q] / 255) - lin(a[q] / 255)) * i / 16));
            [mix addObject:(__bridge id)rgb(c)];
        }
        g_line.fade.colors = mix;
        g_line.on.name = @"line";
        g_line.fade.startPoint = CGPointMake(0, 0.5);
        g_line.fade.endPoint = CGPointMake(1, 0.5);
        g_line.knob.backgroundColor = rgb(0xff3550);
        g_line.knob.shadowOpacity = 0.6f;
        g_line.knob.shadowRadius = 5;
        g_line.knob.shadowOffset = CGSizeZero;
        [g_line.on addSublayer:g_line.fade];
        for (CALayer *x in @[g_line.on, g_line.knob, g_line.time]) [g_line.all addSublayer:x];
        g_line.all.zPosition = 1;
        g_line.all.name = @"song";
        [home addSublayer:g_line.all];
        // Upwards from the window's lower edge, whichever way the toolkit counts.
        if (g_line.all.contentsAreFlipped) g_line.all.geometryFlipped = YES;
        g_line.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(g_line.timer, ^{ line_look(); });
        dispatch_source_set_timer(g_line.timer, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
        dispatch_resume(g_line.timer);
    }
    if (zoom != g_line.zoom) g_line.shown = -1;
    bool runs = g_line.what || g_line.wake > 0, shall = what || wake > 0;
    g_line.what = what; g_line.at = at; g_line.total = total; g_line.wake = wake; g_line.zoom = zoom;
    g_line.since = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (runs != shall) dispatch_source_set_timer(g_line.timer, shall ? dispatch_time(DISPATCH_TIME_NOW, 0) : DISPATCH_TIME_FOREVER, shall ? 250 * NSEC_PER_MSEC : DISPATCH_TIME_FOREVER, 25 * NSEC_PER_MSEC);
    g_line.all.hidden = !what;
    if (what) line_look();
}

// How far the pointer is from the window's lower edge, in points; -1 when it is not in the window.
double bl_test_up = -1; // for tests, where no real pointer is over the window
double bl_pointer_up(void) {
    if (bl_testing) return bl_test_up;
    NSPoint p = g_window.mouseLocationOutsideOfEventStream;
    return !NSPointInRect(p, g_window.contentView.bounds) ? -1 : p.y;
}

// ---- textures the visuals are drawn on; the window shows them

// The window reads a picture as sRGB, and brightens it once more when it is not marked so. The visuals write finished sRGB
// values, so each of the n / 2 textures is made as sRGB for the window, and has a plain view to be drawn through: out holds
// the textures, then their views.
int32_t bl_textures(uint64_t w, uint64_t h, uint64_t *out, uint64_t n) {
    @autoreleasepool {
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm_sRGB width:w height:h mipmapped:NO];
        t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
        t.storageMode = MTLStorageModePrivate;
        for (uint64_t i = 0; i < n / 2; i++) {
            id<MTLTexture> x = [d newTextureWithDescriptor:t];
            id<MTLTexture> plain = [x newTextureViewWithPixelFormat:MTLPixelFormatBGRA8Unorm];
            if (!x || !plain) return 0;
            out[i] = (uint64_t)(uintptr_t)(__bridge_retained void *)x;
            out[i + n / 2] = (uint64_t)(uintptr_t)(__bridge_retained void *)plain;
        }
        return 1;
    }
}
void bl_texture_free(uint64_t t) { if (t) { id x = (__bridge_transfer id)(void *)(uintptr_t)t; (void)x; } }

// ---- itself

// The bundle's Resources, "" outside a bundle.
uint64_t bl_resources(uint8_t *out, uint64_t room) {
    @autoreleasepool {
        if (!NSBundle.mainBundle.bundleIdentifier) return 0;
        const char *p = NSBundle.mainBundle.resourcePath.fileSystemRepresentation;
        uint64_t n = strlen(p);
        if (n > room) return 0;
        memcpy(out, p, n);
        return n;
    }
}
// Megabytes in use as Activity Monitor counts them, and the seconds of processor time so far.
double bl_memory(void) {
    task_vm_info_data_t i; mach_msg_type_number_t c = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&i, &c) == KERN_SUCCESS ? i.phys_footprint / 1048576.0 : 0;
}
double bl_cpu(void) {
    struct rusage r; getrusage(RUSAGE_SELF, &r);
    return r.ru_utime.tv_sec + r.ru_stime.tv_sec + (r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6;
}
// Memory that was freed but kept for later goes back to macOS.
void bl_give_back(void) { malloc_zone_pressure_relief(NULL, 0); }
// Everything is saved: the threads that wait for the network need not be waited for.
void bl_leave(void) { [g_window saveFrameUsingName:@"bloodPlayer"]; [NSUserDefaults.standardUserDefaults synchronize]; _exit(0); }
