// Drawn pictures in place of the screen, the same ones as in smbench, so that
// speed and exactness can be measured without the screen recording permission.
#import "apple.h"

@interface Easel : NSObject
@property dispatch_source_t timer;
@property dispatch_queue_t easel;   // pictures are drawn apart from the engine, as macOS does
@property uint64_t who, run;
@property long n;
@property CGContextRef canvas;
@property CVPixelBufferPoolRef pool;
@property CVPixelBufferRef last;
@property bool frozen;
@end
@implementation Easel
- (void)dealloc {
    CGContextRelease(_canvas);
    CVPixelBufferPoolRelease(_pool);
    CVPixelBufferRelease(_last);
}
@end
static NSMutableDictionary<NSNumber *, Easel *> *all;

static void text(CGContextRef c, int h, NSString *s, int x, int y, NSColor *color) {
    static NSFont *font; static dispatch_once_t once;   // macOS now and then has none for a moment
    dispatch_once(&once, ^{ while (!(font = [NSFont monospacedSystemFontOfSize:13 weight:NSFontWeightRegular])) usleep(10000); });
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [s drawAtPoint:NSMakePoint(x, h - y - 18) withAttributes:@{
        NSFontAttributeName: font, NSForegroundColorAttributeName: color}];
}
static void white(CGContextRef c, CGRect r) { CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillRect(c, r); }
static void page(CGContextRef c, int w, int h, long from) {
    white(c, CGRectMake(0, 0, w, h));
    for (int line = 0; line < h / 20; line++) {
        long k = line + from;
        NSString *one = [NSString stringWithFormat:@"%ld let value = source[%ld] // the quick brown fox ", k * 7919 % 10007, k];
        NSColor *color = @[NSColor.blackColor, NSColor.systemRedColor, NSColor.systemBlueColor, NSColor.darkGrayColor][k % 4];
        text(c, h, [@"" stringByPaddingToLength:one.length * (w / 380 + 1) withString:one startingAtIndex:0], 10, line * 20, color);
    }
}

/// Draws picture `n`. Returns whether something changed, and where, top left based.
static bool draw(NSString *scene, CGContextRef c, int w, int h, long n, CGRect *hit) {
    *hit = CGRectMake(0, 0, w, h);
    if (n == 0) { page(c, w, h, 0); return true; }
    if ([scene isEqual:@"idle"]) return false;
    if ([scene isEqual:@"scroll"]) { page(c, w, h, n); return true; }
    if ([scene isEqual:@"flip"]) {   // another window or page now and then, still in between
        if (n % 40) return false;
        page(c, w, h, n * 37);
        return true;
    }
    bool work = [scene isEqual:@"work"];   // a new page, typing, a bit of scrolling, typing
    if (work && n % 120 == 0) { page(c, w, h, n * 37); return true; }
    if (work && n % 120 >= 50 && n % 120 < 80) { page(c, w, h, n / 120 * 120 * 37 + n % 120 - 49); return true; }
    if (work || [scene isEqual:@"typing"]) {
        if (n % 5) return false;
        long i = n / 5, x = 40 + i % 80 * 8, y = 300 + i / 80 % 10 * 20;
        white(c, CGRectMake(x, h - y - 18, 10, 18));
        text(c, h, [NSString stringWithFormat:@"%c", (char)(97 + i % 26)], (int)x, (int)y, NSColor.blackColor);
        *hit = CGRectMake(x, y, 10, 18);
        return true;
    }
    // video: moving colour in a 1280x720 window
    CGRect r = CGRectMake(200, 200, MIN(1280, w - 200), MIN(720, h - 200));
    CGRect flip = CGRectMake(r.origin.x, h - CGRectGetMaxY(r), r.size.width, r.size.height);
    CGContextSaveGState(c);
    CGContextClipToRect(c, flip);
    double t = n / 30.0;
    CGFloat colors[8] = {0.5 + 0.5 * sin(t), 0.3, 0.7, 1, 0.1, 0.5 + 0.5 * cos(t), 0.2, 1};
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGGradientRef g = CGGradientCreateWithColorComponents(rgb, colors, NULL, 2);
    CGContextDrawLinearGradient(c, g, flip.origin, CGPointMake(CGRectGetMaxX(flip), CGRectGetMaxY(flip)), 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(rgb);
    for (int k = 0; k < 40; k++) {
        double a = t + k * 0.6;
        CGContextSetRGBFillColor(c, k % 5 / 5.0, k % 7 / 7.0, k % 3 / 3.0, 1);
        CGContextFillEllipseInRect(c, CGRectMake(CGRectGetMidX(flip) + 500 * cos(a * 0.7), CGRectGetMidY(flip) + 280 * sin(a), 60, 60));
    }
    CGContextRestoreGState(c);
    *hit = r;
    return true;
}

/// Nothing new is drawn once this returns.
void ap_draw_stop(uint64_t who) {
    Easel *p = all[@(who)];
    if (!p || p.frozen) return;
    p.frozen = true;
    dispatch_source_cancel(p.timer);
    dispatch_sync(p.easel, ^{});
}

void ap_draw(uint64_t who, uint64_t run, const uint8_t *name, size_t n, uint64_t w, uint64_t h, uint64_t hz) {
    if (!all) all = [NSMutableDictionary new];
    ap_draw_stop(who);
    NSString *scene = [[NSString alloc] initWithBytes:name length:n encoding:NSUTF8StringEncoding];
    Easel *p = all[@(who)] = [Easel new];
    p.who = who;
    p.run = run;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    p.canvas = CGBitmapContextCreate(NULL, w, h, 8, w * 4, rgb, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    CVPixelBufferPoolRef pool = NULL;
    CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferWidthKey: @(w), (id)kCVPixelBufferHeightKey: @(h), (id)kCVPixelBufferIOSurfacePropertiesKey: @{}}, &pool);
    p.pool = pool;
    p.easel = dispatch_queue_create("bench.draw", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    p.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, p.easel);
    dispatch_source_set_timer(p.timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / hz, 0);
    __weak Easel *weak = p;
    dispatch_source_set_event_handler(p.timer, ^{ @autoreleasepool {
        Easel *p = weak;
        CGRect r;
        if (!p || p.frozen) return;
        bool some = draw(scene, p.canvas, (int)w, (int)h, p.n, &r);
        p.n++;
        if (!some) return;
        CVPixelBufferRef b = NULL;
        CVPixelBufferPoolCreatePixelBuffer(NULL, p.pool, &b);
        CVPixelBufferLockBaseAddress(b, 0);
        uint8_t *to = CVPixelBufferGetBaseAddress(b), *from = CGBitmapContextGetData(p.canvas);
        size_t step = CVPixelBufferGetBytesPerRow(b);
        for (size_t y = 0; y < h; y++) memcpy(to + y * step, from + y * w * 4, w * 4);
        CVPixelBufferUnlockBaseAddress(b, 0);
        int32_t c[4] = {r.origin.x, r.origin.y, CGRectGetMaxX(r), CGRectGetMaxY(r)};
        CVPixelBufferRelease(p.last);
        p.last = CVPixelBufferRetain(b);
        ap_picture(p.who, p.run, b, ap_now(), p.n > 1, c, 4);
        CVPixelBufferRelease(b);
    } });
    dispatch_resume(p.timer);
}

/// The last picture as raw BGRA, for comparison with what the browser has.
uint64_t ap_draw_save(uint64_t who, const uint8_t *path, size_t n) {
    CVPixelBufferRef b = all[@(who)].last;
    if (!b) return 0;
    CVPixelBufferLockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b);
    NSMutableData *raw = [NSMutableData dataWithCapacity:w * h * 4];
    for (size_t y = 0; y < h; y++) [raw appendBytes:(uint8_t *)CVPixelBufferGetBaseAddress(b) + y * CVPixelBufferGetBytesPerRow(b) length:w * 4];
    CVPixelBufferUnlockBaseAddress(b, kCVPixelBufferLock_ReadOnly);
    return [raw writeToFile:[[NSString alloc] initWithBytes:path length:n encoding:NSUTF8StringEncoding] atomically:NO];
}

/// Nanoseconds since 1970.
uint64_t ap_wall(void) { return clock_gettime_nsec_np(CLOCK_REALTIME); }

/// Every line of standard input becomes an event, number 12.
void ap_line_reader(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char line[256];
        while (fgets(line, sizeof line, stdin)) ap_post((Event){.kind = 12}, line, strcspn(line, "\n"));
        ap_post((Event){.kind = 12}, "end", 3);
    });
}
