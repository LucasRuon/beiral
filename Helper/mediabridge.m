// Bridge to MediaRemote (the system’s private Now Playing framework).
// Written from scratch for Beiral. On macOS 15.4+, only Apple processes can
// use MediaRemote, so /usr/bin/perl (an Apple binary) loads this library
// and runs it in its process. Entry points installed as XSUBs by perl:
//   mn_stream   -> prints one JSON line per Now Playing change (never returns)
//   mn_command  -> runs the command in $MN_CMD ("play", "pause", "toggle", "next",
//                  "previous", "seek:<seconds>") and returns
#import <Foundation/Foundation.h>
#include <dlfcn.h>

typedef void (^MNInfoBlock)(CFDictionaryRef);
typedef void (^MNBoolBlock)(Boolean);
typedef void (^MNClientBlock)(id);

static void (*MRGetInfo)(dispatch_queue_t, MNInfoBlock);
static void (*MRGetPlaying)(dispatch_queue_t, MNBoolBlock);
static void (*MRGetClient)(dispatch_queue_t, MNClientBlock);
static void (*MRRegister)(dispatch_queue_t);
static Boolean (*MRSend)(int, id);
static void (*MRSetElapsed)(double);
static CFStringRef (*MRClientBundle)(id);
static CFStringRef (*MRClientParentBundle)(id);

static BOOL load(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) return NO;
    MRGetInfo = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    MRGetPlaying = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    MRGetClient = dlsym(h, "MRMediaRemoteGetNowPlayingClient");
    MRRegister = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    MRSend = dlsym(h, "MRMediaRemoteSendCommand");
    MRSetElapsed = dlsym(h, "MRMediaRemoteSetElapsedTime");
    MRClientBundle = dlsym(h, "MRNowPlayingClientGetBundleIdentifier");
    MRClientParentBundle = dlsym(h, "MRNowPlayingClientGetParentAppBundleIdentifier");
    return MRGetInfo && MRGetPlaying && MRGetClient && MRRegister && MRSend;
}

static id str(id v) { return [v isKindOfClass:NSString.class] ? v : NSNull.null; }
static id num(id v) { return [v isKindOfClass:NSNumber.class] ? v : NSNull.null; }

static NSString *lastLine;
static NSData *lastArt;      // artwork already sent: resend only when it changes
static BOOL artSent;        // the first line always includes the artwork (or its absence)

static void fetch(void);
static NSTimer *pollTimer;

// Reconcile position and catch unnotified changes: every 5 s while playing, every 30 s while stopped.
static void schedulePoll(NSTimeInterval interval) {
    if (pollTimer && pollTimer.timeInterval == interval) return;
    [pollTimer invalidate];
    pollTimer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *t) { fetch(); }];
    pollTimer.tolerance = interval / 5;
}

static void emit(NSDictionary *d) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (!j) return;
    NSString *line = [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding];
    if ([line isEqualToString:lastLine]) return;
    lastLine = line;
    fputs(line.UTF8String, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

static void fetch(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    MRGetClient(q, ^(id client) {
        NSString *bundle = nil;
        if (client) {
            CFStringRef b = MRClientParentBundle ? MRClientParentBundle(client) : NULL;
            if (!b && MRClientBundle) b = MRClientBundle(client);
            bundle = (__bridge NSString *)b;
        }
        MRGetPlaying(q, ^(Boolean playing) {
            MRGetInfo(q, ^(CFDictionaryRef cf) {
                NSDictionary *i = (__bridge NSDictionary *)cf;
                schedulePoll(i.count && playing ? 5 : 30);
                if (!i.count) { emit(@{@"none": @YES}); return; }
                NSData *art = i[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSMutableDictionary *o = [NSMutableDictionary dictionary];
                o[@"bundle"] = bundle ?: NSNull.null;
                o[@"playing"] = playing ? @YES : @NO;
                o[@"title"] = str(i[@"kMRMediaRemoteNowPlayingInfoTitle"]);
                o[@"artist"] = str(i[@"kMRMediaRemoteNowPlayingInfoArtist"]);
                o[@"album"] = str(i[@"kMRMediaRemoteNowPlayingInfoAlbum"]);
                o[@"duration"] = num(i[@"kMRMediaRemoteNowPlayingInfoDuration"]);
                o[@"elapsed"] = num(i[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
                o[@"rate"] = num(i[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
                NSDate *ts = i[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                o[@"timestamp"] = [ts isKindOfClass:NSDate.class] ? @(ts.timeIntervalSince1970) : NSNull.null;
                // Missing "artwork" key means unchanged artwork; avoid encoding and sending hundreds of KB again.
                if (![art isKindOfClass:NSData.class]) art = nil;
                if (!artSent || (art != lastArt && !(art && lastArt && [art isEqualToData:lastArt]))) {
                    artSent = YES;
                    o[@"artwork"] = art ? [art base64EncodedStringWithOptions:0] : NSNull.null;
                    lastArt = [art copy];
                }
                emit(o);
            });
        });
    });
}

void mn_stream(void *interp, void *cv) {
    @autoreleasepool {
        if (!load()) { emit(@{@"error": @"MediaRemote unavailable"}); return; }
        setvbuf(stdout, NULL, _IOLBF, 0);
        MRRegister(dispatch_get_main_queue());
        for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                              @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil
                                                        usingBlock:^(NSNotification *x) { fetch(); }];
        }
        schedulePoll(30);
        // Exit with the parent app (perl is its child), without polling.
        dispatch_source_t w = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT,
                                                     dispatch_get_main_queue());
        dispatch_source_set_event_handler(w, ^{ exit(0); });
        dispatch_resume(w);
        if (getppid() == 1) exit(0);   // the parent exited before monitoring started
        fetch();
        [[NSRunLoop mainRunLoop] run];
    }
}

void mn_command(void *interp, void *cv) {
    @autoreleasepool {
        if (!load()) return;
        const char *c = getenv("MN_CMD");
        if (!c) return;
        NSString *cmd = @(c);
        if ([cmd hasPrefix:@"seek:"]) {
            if (MRSetElapsed) MRSetElapsed([[cmd substringFromIndex:5] doubleValue]);
        } else {
            // kMRPlay 0, kMRPause 1, kMRTogglePlayPause 2, kMRNextTrack 4, kMRPreviousTrack 5
            NSDictionary *m = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"previous": @5};
            NSNumber *code = m[cmd];
            if (code) MRSend(code.intValue, nil);
        }
        // Allow time for the command to leave the process.
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    }
}
