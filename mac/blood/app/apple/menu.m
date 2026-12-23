// The menu bar item. Blood sends the whole menu as text, one line per entry:
// depth, number, flags, title, separated by tabs. A click comes back as MENU.
#import "apple.h"

static _Atomic bool leaving;   // macOS waits for our answer, as when it shuts down

@interface Bar : NSObject <NSApplicationDelegate>
@property NSStatusItem *item;
@property NSString *text;
@end
static Bar *bar;

@implementation Bar
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    self.item.button.image = [NSImage imageWithSystemSymbolName:@"rectangle.on.rectangle" accessibilityDescription:@"Second Monitor"];
    [self show];
}
- (void)show {
    if (!self.item) return;
    NSMenu *top = [NSMenu new], *sub = nil;
    top.autoenablesItems = NO;
    for (NSString *line in [self.text componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
        if (p.count < 4) continue;
        NSInteger flags = p[2].integerValue;
        NSMenu *in_ = p[0].integerValue && sub ? sub : top;
        if (flags & 4) { [in_ addItem:NSMenuItem.separatorItem]; continue; }
        NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:p[3] action:@selector(click:) keyEquivalent:@""];
        i.target = self;
        i.tag = p[1].integerValue;
        i.state = flags & 1;
        i.enabled = !(flags & 2);
        if (flags & 8) { i.submenu = sub = [NSMenu new]; sub.autoenablesItems = NO; }
        [in_ addItem:i];
    }
    self.item.menu = top;
}
- (void)click:(NSMenuItem *)i { ap_post((Event){.kind = MENU, .who = (uint64_t)i.tag}, NULL, 0); }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a {
    leaving = true;
    ap_post((Event){.kind = QUIT}, NULL, 0);
    return NSTerminateLater;   // the Blood side says goodbye first, then calls ap_exit
}
@end

void ap_menu_start(void) {
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    bar = [Bar new];
    NSApp.delegate = bar;
}

void ap_menu(const uint8_t *p, size_t n) {
    NSString *t = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    dispatch_async(dispatch_get_main_queue(), ^{ bar.text = t; [bar show]; });
}

/// Asks about a new computer. The answer is MENU 1 (allow) or 2.
void ap_ask(const uint8_t *p, size_t n, const uint8_t *code, size_t cn) {
    NSString *who = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    NSString *number = [[NSString alloc] initWithBytes:code length:cn encoding:NSUTF8StringEncoding];
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSAlert *open;
        if (open) [NSApp abortModal];
        NSAlert *a = open = [NSAlert new];
        a.messageText = [NSString stringWithFormat:@"Use this computer as a screen?\n%@", number];
        a.informativeText = [who stringByAppendingString:@" wants to show part of your desktop. Allow it only if it shows this number."];
        [a addButtonWithTitle:@"Allow"];
        [a addButtonWithTitle:@"Don’t Allow"];
        [NSApp activateIgnoringOtherApps:YES];
        NSModalResponse r = [a runModal];
        open = nil;
        if (r != NSModalResponseAbort) ap_post((Event){.kind = MENU, .who = r == NSAlertFirstButtonReturn ? 1 : 2}, NULL, 0);
    });
}
void ap_unask(void) { dispatch_async(dispatch_get_main_queue(), ^{ if (NSApp.modalWindow) [NSApp abortModal]; }); }

void ap_open(const uint8_t *p, size_t n) {
    NSString *s = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:s]]; });
}
void ap_copy(const uint8_t *p, size_t n) {
    NSString *s = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:s forType:NSPasteboardTypeString];
    });
}
void ap_refuse(void) { ap_post((Event){.kind = MENU, .who = 2}, NULL, 0); }

/// Ends the program. If macOS asked for it, it gets its answer first: a "no"
/// would stop a shutdown.
void ap_exit(uint64_t code) {
    if (leaving) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), (__bridge CFTypeRef)@[(id)kCFRunLoopCommonModes, NSModalPanelRunLoopMode], ^{ [NSApp replyToApplicationShouldTerminate:YES]; });
        CFRunLoopWakeUp(CFRunLoopGetMain());
        sleep(2);
    }
    exit((int)code);
}
