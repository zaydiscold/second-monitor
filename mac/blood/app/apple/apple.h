#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <os/log.h>

// Kept in step with `Event` in src/apple.blood: eight words.
typedef struct { uint64_t kind, who, a, b, c, frame, time, size; } Event;
enum { LISTENING = 1, NOT_LISTENING, OPENED, DATA, CLOSED, PICTURE, BLIND, ENCODED, POINTER, MENU, QUIT };

typedef uint64_t (*coder)(uint64_t key, const uint8_t *src, size_t n, uint64_t stride, const uint32_t *rects, size_t rn, uint64_t limit, uint8_t *out, size_t on);
typedef uint64_t (*packer)(const uint8_t *src, size_t n, uint64_t stride, uint64_t w, uint64_t h, uint8_t *scratch, size_t sn, uint8_t *out, size_t on);

uint64_t ap_now(void);
void ap_post(Event e, const void *data, size_t n);
void ap_picture(uint64_t who, uint64_t run, CVPixelBufferRef b, uint64_t at, bool some, const int32_t *rects, size_t n);
void ap_menu_start(void);
