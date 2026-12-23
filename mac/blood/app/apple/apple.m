// The parts only Apple's own code can do: sockets with TLS, reading the
// screen, the video encoder, the menu. Nothing here decides anything. What
// happens goes into one line of events, which the Blood side asks for with
// ap_next, so all of its state lives on one thread.
#import "apple.h"
#import <Accelerate/Accelerate.h>
#import <ImageIO/ImageIO.h>
#import <Network/Network.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <Security/Security.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <VideoToolbox/VideoToolbox.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <pthread.h>
#include <stdatomic.h>

// ---- events

void *objc_autoreleasePoolPush(void);
void objc_autoreleasePoolPop(void *);

typedef struct Node { struct Node *next; Event e; void *data; } Node;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t more = PTHREAD_COND_INITIALIZER;
static Node *first, *last;

uint64_t ap_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

void ap_post(Event e, const void *data, size_t n) {
    Node *it = calloc(1, sizeof(Node) + n);
    it->e = e;
    it->e.size = n;
    it->data = it + 1;
    if (n) memcpy(it->data, data, n);
    pthread_mutex_lock(&lock);
    if (last) last->next = it; else first = it;
    last = it;
    pthread_cond_signal(&more);
    pthread_mutex_unlock(&lock);
}

static void say(uint64_t kind, uint64_t who, uint64_t a, NSString *text) {
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    ap_post((Event){.kind = kind, .who = who, .a = a}, d.bytes, d.length);
}

/// 1: an event. 0: none until `until`. 2: `buf` is too small, e.size is needed.
uint64_t ap_next(uint64_t until, uint64_t *words, size_t nwords, uint8_t *buf, size_t room) {
    static void *pool;   // whatever Apple's code left behind since the last call
    if (pool) objc_autoreleasePoolPop(pool);
    pool = objc_autoreleasePoolPush();
    pthread_mutex_lock(&lock);
    while (!first) {
        uint64_t now = ap_now();
        if (now >= until) { pthread_mutex_unlock(&lock); return 0; }
        uint64_t left = until - now;
        struct timespec t = {(time_t)(left / NSEC_PER_SEC), (long)(left % NSEC_PER_SEC)};
        pthread_cond_timedwait_relative_np(&more, &lock, &t);
    }
    Node *it = first;
    memcpy(words, &it->e, MIN(sizeof(Event), nwords * 8));
    if (it->e.size > room) { pthread_mutex_unlock(&lock); return 2; }
    first = it->next;
    if (!first) last = NULL;
    pthread_mutex_unlock(&lock);
    if (it->e.size) memcpy(buf, it->data, it->e.size);
    free(it);
    return 1;
}

// ---- network

typedef struct { __strong nw_connection_t c; } Slot;
static NSMutableDictionary<NSNumber *, nw_connection_t> *conns;
static dispatch_queue_t net;
static uint64_t nextConn = 1;
static nw_listener_t listeners[2];

/// Looks at the first byte of a connection: TLS starts with 0x16, and gets
/// encryption added; anything else passes through to be redirected.
static nw_protocol_definition_t doorman(nw_protocol_options_t tls) {
    return nw_framer_create_definition("Doorman", NW_FRAMER_CREATE_FLAGS_DEFAULT, ^nw_framer_start_result_t(nw_framer_t f) {
        __block bool decided = false;
        nw_framer_set_input_handler(f, ^size_t(nw_framer_t f) {
            if (!decided) {
                __block int byte = -1;
                nw_framer_parse_input(f, 1, 1, NULL, ^size_t(uint8_t *p, size_t n, bool end) {
                    if (n) byte = p[0];
                    return 0;   // only look
                });
                if (byte < 0) return 1;
                decided = true;
                if (byte == 0x16 && !nw_framer_prepend_application_protocol(f, tls)) {
                    nw_framer_mark_failed_with_error(f, EPROTO);
                    return 0;
                }
                nw_framer_pass_through_output(f);
                nw_framer_mark_ready(f);
            }
            for (;;) {   // all of it by hand: passing input through would lose the byte looked at
                __block size_t here = 0;
                nw_framer_parse_input(f, 1, 65536, NULL, ^size_t(uint8_t *p, size_t n, bool end) { here = n; return 0; });
                if (!here || !nw_framer_deliver_input_no_copy(f, here, nw_framer_message_create(f), false)) return 1;
            }
        });
        nw_framer_set_output_handler(f, ^(nw_framer_t f, nw_framer_message_t m, size_t n, bool end) {});
        return nw_framer_start_result_will_mark_ready;
    });
}

static sec_identity_t identity(const uint8_t *p12, size_t n, NSString *password) {
    NSMutableDictionary *o = [@{(id)kSecImportExportPassphrase: password} mutableCopy];
    if (@available(macOS 15, *)) o[(id)kSecImportToMemoryOnly] = @YES;
    CFArrayRef items = NULL;
    if (SecPKCS12Import((__bridge CFDataRef)[NSData dataWithBytes:p12 length:n], (__bridge CFDictionaryRef)o, &items) || !items) return nil;
    NSArray *all = CFBridgingRelease(items);
    id it = [all.firstObject objectForKey:(id)kSecImportItemIdentity];
    return it ? sec_identity_create((__bridge SecIdentityRef)it) : nil;
}

static void receive(uint64_t id, nw_connection_t c) {
    nw_connection_receive(c, 1, 65536, ^(dispatch_data_t d, nw_content_context_t ctx, bool end, nw_error_t err) {
        if (!conns[@(id)]) return;
        if (d) {
            nw_protocol_metadata_t t = nw_connection_copy_protocol_metadata(c, nw_protocol_copy_tls_definition());
            const void *p; size_t n;
            dispatch_data_t flat = dispatch_data_create_map(d, &p, &n);
            ap_post((Event){.kind = DATA, .who = id, .a = t != nil, .time = ap_now()}, p, n);
            (void)flat;
        }
        if (err || (end && !d)) { ap_post((Event){.kind = CLOSED, .who = id}, NULL, 0); return; }
        receive(id, c);
    });
}

/// Puts what we send into the fast lane of the Wi-Fi all the way. The service
/// class only counts for the way from this Mac to the router. The router goes by
/// the label in the packet (DSCP), and without one lets the picture wait behind
/// every download. AF41 is the label for live video (RFC 8837). Network.framework
/// has no setting for it, so find the socket by who is at its other end.
void ap_log(const uint8_t *p, size_t n);
static void fast_lane(const struct sockaddr *peer) {
    const char *test = getenv("SM_LABEL");   // for measuring: another label, or "swap" for with and without in turns
    bool swap = test && !strcmp(test, "swap");
    int label = (test && !swap ? atoi(test) : 34) << 2;
    const struct sockaddr_in *who = (const void *)peer;
    if (peer->sa_family != AF_INET) return;
    for (int fd = 3, top = MIN(getdtablesize(), 4096); fd < top; fd++) {
        struct sockaddr_in a; socklen_t n = sizeof a;
        if (getpeername(fd, (struct sockaddr *)&a, &n) || a.sin_family != AF_INET) continue;
        if (a.sin_port != who->sin_port || a.sin_addr.s_addr != who->sin_addr.s_addr) continue;
        setsockopt(fd, IPPROTO_IP, IP_TOS, &label, sizeof label);
        if (swap) {
            static dispatch_source_t turn;
            if (turn) dispatch_source_cancel(turn);
            turn = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, net);
            dispatch_source_set_timer(turn, DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC, 0);
            __block int now = 0;
            dispatch_source_set_event_handler(turn, ^{
                now = now ? 0 : label;
                char line[40]; int n = snprintf(line, sizeof line, "label %d %s", now >> 2, setsockopt(fd, IPPROTO_IP, IP_TOS, &now, sizeof now) ? "refused" : "set");
                ap_log((uint8_t *)line, n);
            });
            dispatch_resume(turn);
        }
        return;
    }
}

static void accept_(nw_connection_t c, bool secure) {
    nw_endpoint_t e = nw_connection_copy_endpoint(c);
    const struct sockaddr *sa = nw_endpoint_get_type(e) == nw_endpoint_type_address ? nw_endpoint_get_address(e) : NULL;
    uint8_t raw[16]; size_t n = 0;
    if (sa && sa->sa_family == AF_INET) { memcpy(raw, &((struct sockaddr_in *)sa)->sin_addr, n = 4); }
    if (sa && sa->sa_family == AF_INET6) { memcpy(raw, &((struct sockaddr_in6 *)sa)->sin6_addr, n = 16); }
    if (!n) { nw_connection_cancel(c); return; }
    uint64_t id = nextConn++;
    conns[@(id)] = c;
    ap_post((Event){.kind = OPENED, .who = id, .a = secure}, raw, n);
    nw_connection_set_queue(c, net);
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t err) {
        if (s == nw_connection_state_ready) fast_lane(nw_endpoint_get_address(e));
        if (s == nw_connection_state_failed) nw_connection_cancel(c);
        if (s == nw_connection_state_cancelled) {
            nw_connection_set_state_changed_handler(c, nil);
            [conns removeObjectForKey:@(id)];
            ap_post((Event){.kind = CLOSED, .who = id}, NULL, 0);
        }
    });
    nw_connection_start(c);
    receive(id, c);
}

/// `which` 0 is the encrypted door, 1 the plain one (no identity).
uint64_t ap_listen(uint64_t which, uint64_t port, const uint8_t *p12, size_t n, const uint8_t *pw, size_t pn) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        conns = [NSMutableDictionary new];
        net = dispatch_queue_create("second-monitor.net", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    });
    nw_protocol_options_t tls = nil;
    if (n) {
        sec_identity_t me = identity(p12, n, [[NSString alloc] initWithBytes:pw length:pn encoding:NSUTF8StringEncoding]);
        if (!me) return 1;
        tls = nw_tls_create_options();
        sec_protocol_options_t s = nw_tls_copy_sec_protocol_options(tls);
        sec_protocol_options_set_local_identity(s, me);
        sec_protocol_options_set_min_tls_protocol_version(s, tls_protocol_version_TLSv12);
        sec_protocol_options_add_tls_application_protocol(s, "http/1.1");
    }
    nw_parameters_t ps = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, ^(nw_protocol_options_t t) {
        nw_tcp_options_set_no_delay(t, true);
        nw_tcp_options_set_enable_keepalive(t, true);
        nw_tcp_options_set_keepalive_idle_time(t, 5);
        nw_tcp_options_set_keepalive_interval(t, 2);
        nw_tcp_options_set_keepalive_count(t, 4);
    });
    if (tls) nw_protocol_stack_prepend_application_protocol(nw_parameters_copy_default_protocol_stack(ps), nw_framer_create_options(doorman(tls)));
    nw_parameters_set_reuse_local_address(ps, true);
    nw_parameters_set_service_class(ps, nw_service_class_interactive_video);
    // IPv4 only: macOS refuses the label of the fast lane on a socket that takes
    // both kinds, and Network.framework does not share a port between two. The
    // address people type is an IPv4 one, and a browser that has a name tries both.
    nw_ip_options_set_version(nw_protocol_stack_copy_internet_protocol(nw_parameters_copy_default_protocol_stack(ps)), nw_ip_version_4);
    nw_listener_t l = nw_listener_create_with_port([NSString stringWithFormat:@"%llu", port].UTF8String, ps);
    if (!l) return 2;
    nw_listener_set_queue(l, net);
    nw_listener_set_state_changed_handler(l, ^(nw_listener_state_t s, nw_error_t err) {
        if (s == nw_listener_state_ready) say(LISTENING, which, nw_listener_get_port(l), @"");
        if (s == nw_listener_state_failed || s == nw_listener_state_waiting) {
            bool taken = err && nw_error_get_error_domain(err) == nw_error_domain_posix && nw_error_get_error_code(err) == EADDRINUSE;
            NSString *why = err ? CFBridgingRelease(CFErrorCopyDescription((__bridge CFErrorRef)CFBridgingRelease(nw_error_copy_cf_error(err)))) : @"";
            nw_listener_cancel(l);
            say(NOT_LISTENING, which, taken, why);
        }
    });
    nw_listener_set_new_connection_handler(l, ^(nw_connection_t c) { accept_(c, tls != nil); });
    if (listeners[which & 1]) nw_listener_cancel(listeners[which & 1]);
    listeners[which & 1] = l;
    nw_listener_start(l);
    return 0;
}

void ap_unlisten(uint64_t which) {
    if (listeners[which & 1]) nw_listener_cancel(listeners[which & 1]);
    listeners[which & 1] = nil;
}

static dispatch_data_t copied(const uint8_t *p, size_t n) { return dispatch_data_create(p, n, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT); }

static void send_(uint64_t id, dispatch_data_t d, uint64_t last) {
    dispatch_async(net, ^{
        nw_connection_t c = conns[@(id)];
        if (!c) return;
        nw_connection_send(c, d, last ? NW_CONNECTION_FINAL_MESSAGE_CONTEXT : NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t err) {
            if (err) nw_connection_cancel(c);
            // 1: the other side may still be reading. 2: a goodbye it has no answer to.
            else if (last) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, last == 2 ? 20 * NSEC_PER_MSEC : NSEC_PER_SEC), net, ^{ nw_connection_cancel(c); });
        });
    });
}

void ap_send(uint64_t id, const uint8_t *head, size_t hn, const uint8_t *body, size_t bn, uint64_t last) {
    dispatch_data_t d = copied(head, hn);
    if (bn) d = dispatch_data_create_concat(d, copied(body, bn));
    send_(id, d, last);
}

void ap_close(uint64_t id) {
    dispatch_async(net, ^{ nw_connection_t c = conns[@(id)]; if (c) nw_connection_cancel(c); });
}

/// This Mac's addresses that another computer could open, a cable first.
uint64_t ap_addresses(uint8_t *out, size_t room) {
    struct ifaddrs *all = NULL;
    if (getifaddrs(&all)) return 0;
    NSMutableArray *cable = [NSMutableArray new], *air = [NSMutableArray new];
    for (struct ifaddrs *p = all; p; p = p->ifa_next) {
        bool en = !strncmp(p->ifa_name, "en", 2), bridge = !strncmp(p->ifa_name, "bridge", 6);
        if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET || !(en || bridge)) continue;
        if ((p->ifa_flags & (IFF_UP | IFF_RUNNING)) != (IFF_UP | IFF_RUNNING)) continue;
        char text[64];
        inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, text, sizeof text);
        [bridge || !strncmp(text, "169.254.", 8) ? cable : air addObject:@(text)];
    }
    freeifaddrs(all);
    NSData *d = [[[cable arrayByAddingObjectsFromArray:air] componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    size_t n = MIN(room, d.length);
    memcpy(out, d.bytes, n);
    return n;
}

// ---- pictures

void ap_frame_free(uint64_t h) { if (h) CVPixelBufferRelease((CVPixelBufferRef)h); }

uint64_t ap_frame_blank(uint64_t w, uint64_t h) {
    CVPixelBufferRef b = NULL;
    CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &b);
    return (uint64_t)b;
}

typedef struct { uint8_t *p; size_t n; } Piece;
static Piece *pieces;
static size_t npieces, roomPieces;
static packer pack;

void ap_use_packer(packer p) { pack = p; }

static uint8_t *workspace(size_t need) {   // memory each thread keeps, given back when it ends
    static pthread_key_t key;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pthread_key_create(&key, free); });
    size_t *m = pthread_getspecific(key);
    if (!m || m[0] < need) {
        free(m);
        m = malloc(need + 64);
        m[0] = need;
        pthread_setspecific(key, m);
    }
    return (uint8_t *)m + 64;
}

static Piece keep(const void *p, size_t n) { Piece k = {malloc(n ?: 1), n}; memcpy(k.p, p, n); return k; }

static Piece exact(const uint8_t *at, size_t stride, size_t w, size_t h) {
    size_t size = w * h * 4, scratch = size * 3 + 64, room = size + size / 64 + 256;
    uint8_t *m = workspace(scratch + room);
    uint64_t n = pack(at, stride * (h - 1) + w * 4, stride, w, h, m, scratch, m + scratch, room);
    return keep(m + scratch, n);
}

static Piece jpeg(const uint8_t *at, size_t stride, size_t w, size_t h) {
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate((void *)at, w, h, 8, stride, rgb, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGImageRef i = CGBitmapContextCreateImage(c);
    NSMutableData *out = [NSMutableData new];
    CGImageDestinationRef d = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, (__bridge CFStringRef)UTTypeJPEG.identifier, 1, NULL);
    CGImageDestinationAddImage(d, i, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality: @0.7});
    CGImageDestinationFinalize(d);
    CFRelease(d); CGImageRelease(i); CGContextRelease(c); CGColorSpaceRelease(rgb);
    return keep(out.bytes, out.length);
}

void ap_pack_clear(void) { for (size_t i = 0; i < npieces; i++) free(pieces[i].p); npieces = 0; }

/// Packs rectangles (x, y, w, h as 16 bits each) on all cores, after those
/// packed before. Sizes go to `sizes`. Returns the bytes, or 0 for a failure.
uint64_t ap_pack(uint64_t frame, const uint8_t *rects, size_t rn, uint64_t photo, uint8_t *sizes, size_t sn) {
    size_t n = rn / 8;
    if (!n || sn < n * 4) return 0;
    if (npieces + n > roomPieces) pieces = realloc(pieces, (roomPieces = (npieces + n) * 2) * sizeof(Piece));
    CVPixelBufferRef b = (CVPixelBufferRef)frame;
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    const uint8_t *base = CVPixelBufferGetBaseAddress(b);
    size_t stride = CVPixelBufferGetBytesPerRow(b);
    Piece *to = pieces + npieces;
    void (^one)(size_t) = ^(size_t i) { @autoreleasepool {
        uint16_t r[4];
        memcpy(r, rects + i * 8, 8);
        const uint8_t *at = base + r[1] * stride + r[0] * 4;
        to[i] = photo ? jpeg(at, stride, r[2], r[3]) : exact(at, stride, r[2], r[3]);
    } };
    if (n == 1) one(0); else dispatch_apply(n, DISPATCH_APPLY_AUTO, one);
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    npieces += n;
    uint64_t sum = 0;
    bool good = true;
    for (size_t i = 0; i < n; i++) {
        uint32_t size = (uint32_t)to[i].n;
        memcpy(sizes + i * 4, &size, 4);
        sum += size;
        good = good && size;
    }
    return good ? sum : 0;
}

static coder code;
void ap_use_coder(coder c) { code = c; }

/// Codes rectangles (x, y, w, h as 32 bits each) with the encoder `key`.
/// Returns the bytes, or 0 when they would be more than `limit`.
uint64_t ap_code(uint64_t frame, uint64_t key, const uint32_t *rects, size_t rn, uint64_t limit, uint8_t *out, size_t on) {
    CVPixelBufferRef b = (CVPixelBufferRef)frame;
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    size_t stride = CVPixelBufferGetBytesPerRow(b), w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b);
    uint64_t n = code(key, CVPixelBufferGetBaseAddress(b), stride * (h - 1) + w * 4, stride, rects, rn, limit, out, on);
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    return n;
}

/// Sends `head` and everything packed, without another copy.
void ap_send_packed(uint64_t id, const uint8_t *head, size_t hn) {
    dispatch_data_t d = copied(head, hn);
    for (size_t i = 0; i < npieces; i++)
        d = dispatch_data_create_concat(d, dispatch_data_create(pieces[i].p, pieces[i].n, NULL, DISPATCH_DATA_DESTRUCTOR_FREE));
    npieces = 0;
    send_(id, d, false);
}

// ---- reading the screen

@interface Eye : NSObject <SCStreamOutput, SCStreamDelegate>
@property uint64_t who, run;
@property bool over;
@property SCStream *stream;
@end
static NSMutableDictionary<NSNumber *, Eye *> *eyes;   // only used by the Blood thread

static dispatch_queue_t eyeQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("second-monitor.eye", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}

@implementation Eye
- (void)stream:(SCStream *)s didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    CVPixelBufferRef b = CMSampleBufferGetImageBuffer(sample);
    NSArray *all = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false);
    NSDictionary *info = all.firstObject;
    if (self.over || !b || [info[SCStreamFrameInfoStatus] integerValue] != SCFrameStatusComplete) return;
    uint64_t now = ap_now(), at = now;
    if (info[SCStreamFrameInfoDisplayTime]) {
        static mach_timebase_info_data_t t;
        if (!t.denom) mach_timebase_info(&t);
        at = [info[SCStreamFrameInfoDisplayTime] unsignedLongLongValue] * t.numer / t.denom;
    }
    NSArray *dirty = info[SCStreamFrameInfoDirtyRects];
    int32_t *r = malloc(16 * dirty.count + 16);
    size_t n = 0;
    for (id d in dirty) {
        CGRect c;
        if ([d isKindOfClass:NSValue.class]) c = [d rectValue];
        else if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)d, &c)) continue;
        r[n++] = floor(CGRectGetMinX(c)); r[n++] = floor(CGRectGetMinY(c));
        r[n++] = ceil(CGRectGetMaxX(c)); r[n++] = ceil(CGRectGetMaxY(c));
    }
    ap_picture(self.who, self.run, b, MIN(at, now), dirty != nil, r, n);
    free(r);
}
- (void)stream:(SCStream *)s didStopWithError:(NSError *)e {
    if (!self.over) say(BLIND, self.who, self.run, e.localizedDescription);
}
@end

void ap_picture(uint64_t who, uint64_t run, CVPixelBufferRef b, uint64_t at, bool some, const int32_t *rects, size_t n) {
    CVPixelBufferRetain(b);
    ap_post((Event){.kind = PICTURE, .who = who, .a = run, .b = some, .frame = (uint64_t)b, .time = at,
        .c = CVPixelBufferGetWidth(b) << 32 | CVPixelBufferGetHeight(b)}, rects, n * 4);
}

static void look(Eye *eye, uint32_t display, size_t w, size_t h, int tries) {
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *all, NSError *err) {
        if (eye.over) return;
        SCDisplay *it = nil;
        for (SCDisplay *d in all.displays) if (d.displayID == display) it = d;
        if (!it && tries > 0 && !err) {   // a new screen takes a moment to be listed
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), eyeQueue(), ^{ look(eye, display, w, h, tries - 1); });
            return;
        }
        if (!it) return say(BLIND, eye.who, eye.run, err.localizedDescription ?: @"macOS does not offer the extra screen for capture");
        SCStreamConfiguration *c = [SCStreamConfiguration new];
        c.width = w;
        c.height = h;
        c.minimumFrameInterval = kCMTimeZero;   // the screen's own rate; asking for that number drops some
        c.pixelFormat = kCVPixelFormatType_32BGRA;
        c.colorSpaceName = kCGColorSpaceSRGB;
        c.queueDepth = 6;
        c.showsCursor = NO;
        c.scalesToFit = YES;
        c.preservesAspectRatio = NO;            // or rounding leaves a dark edge
        SCStream *s = [[SCStream alloc] initWithFilter:[[SCContentFilter alloc] initWithDisplay:it excludingWindows:@[]] configuration:c delegate:eye];
        NSError *bad = nil;
        if (![s addStreamOutput:eye type:SCStreamOutputTypeScreen sampleHandlerQueue:eyeQueue() error:&bad]) return say(BLIND, eye.who, eye.run, bad.localizedDescription);
        eye.stream = s;
        [s startCaptureWithCompletionHandler:^(NSError *e) {
            if (e && !eye.over) say(BLIND, eye.who, eye.run, e.localizedDescription);
            if (eye.over) [s stopCaptureWithCompletionHandler:nil];
        }];
    }];
}

uint64_t ap_may_look(void) { return CGPreflightScreenCaptureAccess(); }

void ap_blink(uint64_t who) {
    Eye *old = eyes[@(who)];
    old.over = true;
    if (old.stream) [old.stream stopCaptureWithCompletionHandler:^(NSError *e) {}];
    [eyes removeObjectForKey:@(who)];
}

void ap_look(uint64_t who, uint64_t run, uint32_t display, uint64_t w, uint64_t h) {
    if (!eyes) eyes = [NSMutableDictionary new];
    ap_blink(who);
    Eye *e = [Eye new];
    e.who = who;
    e.run = run;
    eyes[@(who)] = e;
    look(e, display, w, h, 30);
}

// ---- video

/// Everything happens on `worker`: starting one takes a few tenths of a second,
/// and all programs wait for the same hardware.
typedef struct { VTCompressionSessionRef s; bool software; uint64_t kind; dispatch_queue_t worker; } Encoder;

/// `kind` counts down from the best encoder to whatever this Mac has; 3 runs
/// on the processor. NULL when this one is not available.
static VTCompressionSessionRef session(uint64_t w, uint64_t h, uint64_t fps, uint64_t bitrate, uint64_t kind) {
    NSDictionary *spec = @[
        @{(id)kVTVideoEncoderSpecification_EnableLowLatencyRateControl: @YES, (id)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES},
        @{(id)kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES}, @{},
        @{(id)kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: @NO}][kind];
    VTCompressionSessionRef s = NULL;
    if (VTCompressionSessionCreate(NULL, (int)w, (int)h, kCMVideoCodecType_H264, (__bridge CFDictionaryRef)spec, NULL, NULL, NULL, NULL, &s)) return NULL;
    NSDictionary *set = @{
        (id)kVTCompressionPropertyKey_RealTime: @YES,
        (id)kVTCompressionPropertyKey_AllowFrameReordering: @NO,
        (id)kVTCompressionPropertyKey_MaxFrameDelayCount: @0,
        (id)kVTCompressionPropertyKey_ProfileLevel: (id)kVTProfileLevel_H264_High_AutoLevel,
        (id)kVTCompressionPropertyKey_ExpectedFrameRate: @(fps),
        (id)kVTCompressionPropertyKey_MaxKeyFrameInterval: @1000000,
        (id)kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: @YES,
        (id)kVTCompressionPropertyKey_ColorPrimaries: (id)kCVImageBufferColorPrimaries_ITU_R_709_2,
        (id)kVTCompressionPropertyKey_TransferFunction: (id)kCVImageBufferTransferFunction_sRGB,
        (id)kVTCompressionPropertyKey_YCbCrMatrix: (id)kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        (id)kVTCompressionPropertyKey_AverageBitRate: @(bitrate)};
    for (NSString *k in set) VTSessionSetProperty(s, (__bridge CFStringRef)k, (__bridge CFTypeRef)set[k]);
    VTCompressionSessionPrepareToEncodeFrames(s);
    return s;
}

/// Ready at once; pictures wait for it to start. With `software` it runs on
/// the processor.
uint64_t ap_encoder(uint64_t w, uint64_t h, uint64_t fps, uint64_t bitrate, uint64_t software) {
    Encoder *e = calloc(1, sizeof(Encoder));
    e->software = software;
    e->worker = dispatch_queue_create("second-monitor.encoder", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    dispatch_async(e->worker, ^{ @autoreleasepool {
        for (e->kind = software ? 3 : 0; e->kind < (software ? 4 : 3); e->kind++) if ((e->s = session(w, h, fps, bitrate, e->kind))) return;
    } });
    return (uint64_t)e;
}

static void adjust(Encoder *e, CFStringRef key, uint64_t value) {
    dispatch_async(e->worker, ^{ if (e->s) VTSessionSetProperty(e->s, key, (__bridge CFTypeRef)@(value)); });
}
void ap_encoder_rate(uint64_t h, uint64_t bits) { adjust((Encoder *)h, kVTCompressionPropertyKey_AverageBitRate, bits); }
/// The finest quantiser to use, 1 to 51.
void ap_encoder_detail(uint64_t h, uint64_t finest) { adjust((Encoder *)h, kVTCompressionPropertyKey_MinAllowedFrameQP, finest); }

void ap_encoder_free(uint64_t h) {
    Encoder *e = (Encoder *)h;
    dispatch_async(e->worker, ^{   // which may wait for the hardware
        if (e->s) { VTCompressionSessionInvalidate(e->s); CFRelease(e->s); }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ e->worker = nil; free(e); });
    });
}

static void encoded(uint64_t who, uint64_t turn, uint64_t kind, CMSampleBufferRef sample) {
    Event e = {.kind = ENCODED, .who = who, .a = turn, .c = kind};
    CMBlockBufferRef block = sample ? CMSampleBufferGetDataBuffer(sample) : NULL;
    CMFormatDescriptionRef f = sample ? CMSampleBufferGetFormatDescription(sample) : NULL;
    if (!block || !f) return ap_post(e, NULL, 0);
    NSDictionary *info = ((__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(sample, false)).firstObject;
    bool key = ![info[(id)kCMSampleAttachmentKey_NotSync] boolValue];
    NSMutableData *d = [NSMutableData new];   // each part with its length before it, big endian
    if (key) for (int i = 0; i < 2; i++) {
        const uint8_t *p; size_t n;
        if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &p, &n, NULL, NULL)) return ap_post(e, NULL, 0);
        uint32_t big = htonl((uint32_t)n);
        [d appendBytes:&big length:4];
        [d appendBytes:p length:n];
    }
    size_t at = d.length, n = CMBlockBufferGetDataLength(block);
    d.length = at + n;
    if (CMBlockBufferCopyDataBytes(block, 0, n, (uint8_t *)d.mutableBytes + at)) return ap_post(e, NULL, 0);
    e.b = key ? 2 : 1;
    ap_post(e, d.bytes, d.length);
}

/// Answers with ENCODED: b is 0 for a skipped picture, 1, 2 for a key frame, or
/// 3 when there is no such encoder; c is its kind.
void ap_encode(uint64_t h, uint64_t who, uint64_t turn, uint64_t frame, uint64_t key, uint64_t quantiser) {
    Encoder *e = (Encoder *)h;
    NSMutableDictionary *o = [NSMutableDictionary new];
    if (key) o[(id)kVTEncodeFrameOptionKey_ForceKeyFrame] = @YES;
    if (quantiser) o[(id)kVTEncodeFrameOptionKey_BaseFrameQP] = @(quantiser);
    CVPixelBufferRef b = CVPixelBufferRetain((CVPixelBufferRef)frame);
    CMTime t = CMTimeMake(ap_now() / 1000, 1000000);
    // for tests: SM_STALL_MS makes the hardware sit on every 150th picture
    static double stall = -1;
    static uint64_t count;
    if (stall < 0) stall = atof(getenv("SM_STALL_MS") ?: "0");
    bool late = stall > 0 && !e->software && ++count % 150 == 0;
    dispatch_async(e->worker, ^{
        if (!e->s) { CVPixelBufferRelease(b); return ap_post((Event){.kind = ENCODED, .who = who, .a = turn, .b = 3}, NULL, 0); }
        uint64_t kind = e->kind;
        OSStatus bad = VTCompressionSessionEncodeFrameWithOutputHandler(e->s, b, t, kCMTimeInvalid, (__bridge CFDictionaryRef)(o.count ? o : nil), NULL,
            ^(OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) { @autoreleasepool {
                if (!late) return encoded(who, turn, kind, status ? NULL : sample);
                id keep = status ? nil : (__bridge id)sample;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, stall * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
                    encoded(who, turn, kind, (__bridge CMSampleBufferRef)keep); });
            } });
        if (bad) encoded(who, turn, kind, NULL);
        // it would keep the picture until told that no more follow
        else if (e->software) VTCompressionSessionCompleteFrames(e->s, kCMTimeInvalid);
        CVPixelBufferRelease(b);
    });
}

// ---- the pointer

/// Where it is, as two 32 bit floats.
uint64_t ap_pointer(void) {
    CGEventRef e = CGEventCreate(NULL);
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    float f[2] = {p.x, p.y};
    uint64_t v;
    memcpy(&v, f, 8);
    return v;
}

/// Grows when the pointer changes its shape, so drawing it can wait until then.
uint64_t ap_pointer_seed(void) {
    static int (*seed)(void); static dispatch_once_t once;
    dispatch_once(&once, ^{ seed = dlsym(RTLD_DEFAULT, "CGSCurrentCursorSeed"); });
    return seed ? (uint32_t)seed() : ap_now() / (NSEC_PER_SEC / 4);
}

/// Answers with POINTER: hot spot and size in points as floats, then a PNG.
void ap_pointer_shape(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ @autoreleasepool {
        NSCursor *c = NSCursor.currentSystemCursor;
        NSSize s = c.image.size;
        if (!c || s.width <= 0 || s.width > 256 || s.height > 256) return;
        NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:s.width * 2 pixelsHigh:s.height * 2
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        r.size = s;
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:r];
        [c.image drawInRect:(NSRect){{0, 0}, s}];
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [r representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        float f[4] = {c.hotSpot.x, c.hotSpot.y, s.width, s.height};
        NSMutableData *d = [NSMutableData dataWithBytes:f length:16];
        [d appendData:png];
        ap_post((Event){.kind = POINTER}, d.bytes, d.length);
    } });
}

// ---- displays: what cannot be said without an Apple object

/// Ask macOS for the mode by name; it likes to come up in another one.
uint64_t ap_display_mode(void *config, uint32_t display, uint64_t w, uint64_t h, uint64_t pixels) {
    NSDictionary *also = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *all = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)also));
    for (id m in all) {
        CGDisplayModeRef d = (__bridge CGDisplayModeRef)m;
        if (CGDisplayModeGetWidth(d) == w && CGDisplayModeGetHeight(d) == h && CGDisplayModeGetPixelWidth(d) == pixels)
            return CGConfigureDisplayWithDisplayMode(config, display, d, NULL) == 0;
    }
    return 0;
}

uint64_t ap_display_pixels(uint32_t id) {
    CGDisplayModeRef m = CGDisplayCopyDisplayMode(id);
    uint64_t w = m ? CGDisplayModeGetPixelWidth(m) : 0;
    CGDisplayModeRelease(m);
    return w;
}

// ---- running

/// The page, built into the program.
static const uint8_t page[] = {
#embed "../../../Sources/SecondMonitorCore/Resources/page.html"
};
uint64_t ap_page(uint8_t *out, size_t room) {
    if (room >= sizeof page) memcpy(out, page, sizeof page);
    return sizeof page;
}

/// The other end of our codec, for the page. `blood/codec/build.sh` makes it.
static const uint8_t decoder[] = {
#embed "../../codec/wasm/codec.wasm"
};
uint64_t ap_decoder(uint8_t *out, size_t room) {
    if (room >= sizeof decoder) memcpy(out, decoder, sizeof decoder);
    return sizeof decoder;
}

/// 0 or 1 to change it. Returns whether the program starts at login.
uint64_t ap_at_login(uint64_t set) {
    SMAppService *me = SMAppService.mainAppService;
    if (set == 1) [me registerAndReturnError:nil];
    if (set == 0) [me unregisterAndReturnError:nil];
    return me.status == SMAppServiceStatusEnabled;
}

static void *thread(void *f) { ((void (*)(void))f)(); return NULL; }

/// Runs `engine` on a thread of its own and the menu here. Does not return.
void ap_run(void (*engine)(void), uint64_t menu) {
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 8 << 20);
    pthread_attr_set_qos_class_np(&a, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_t t;
    pthread_create(&t, &a, thread, engine);
    if (menu) { ap_menu_start(); [NSApp run]; }
    for (;;) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1e9, false);
}
void ap_log(const uint8_t *p, size_t n) {
    static os_log_t log; static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("dev.zaydk.SecondMonitor", "speed"); });
    os_log(log, "%{public}.*s", (int)n, p);
}
