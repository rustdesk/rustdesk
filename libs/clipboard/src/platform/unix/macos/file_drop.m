#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

typedef struct {
    const char *name;
    uint32_t index;
    bool directory;
} RDItem;

typedef struct {
    int32_t x, y;
    const RDItem *items;
    size_t count;
    void *context;
    bool (*write)(void *, uint32_t, const char *);
} RDOffer;

static const NSTimeInterval RDPromiseTimeout = 30;

static BOOL finderAtPoint(CGPoint point) {
    AXUIElementRef desktop = AXUIElementCreateSystemWide();
    AXUIElementRef element = NULL;
    AXUIElementCopyElementAtPosition(desktop, point.x, point.y, &element);
    CFRelease(desktop);
    if (!element) return NO;
    pid_t pid = 0;
    AXUIElementGetPid(element, &pid);
    CFRelease(element);
    return [[[NSRunningApplication runningApplicationWithProcessIdentifier:pid]
             bundleIdentifier] isEqualToString:@"com.apple.finder"];
}

@interface RDFinderDrop : NSObject <NSDraggingSource, NSFilePromiseProviderDelegate>
@property(nonatomic) const RDOffer *offer;
@property(nonatomic, strong) NSPanel *panel;
@property(nonatomic, strong) NSOperationQueue *writers;
@property(nonatomic, strong) NSCondition *writes;
@property(nonatomic, strong) dispatch_semaphore_t ended;
@property(nonatomic) BOOL accepted;
@property(nonatomic) BOOL failed;
@property(nonatomic) NSUInteger completed;
@end

@implementation RDFinderDrop

- (NSEvent *)event:(NSEventType)type {
    NSRect frame = self.panel.contentView.bounds;
    NSPoint location = NSMakePoint(NSMidX(frame), NSMidY(frame));
    return [NSEvent mouseEventWithType:type location:location modifierFlags:0
                            timestamp:NSProcessInfo.processInfo.systemUptime
                         windowNumber:self.panel.windowNumber context:nil
                          eventNumber:0 clickCount:1 pressure:1];
}

- (NSArray<NSDraggingItem *> *)items {
    NSMutableArray *items = [NSMutableArray array];
    NSRect frame = self.panel.contentView.bounds;
    NSImage *icon = [[NSImage alloc] initWithSize:frame.size];
    for (size_t i = 0; i < self.offer->count; i++) {
        RDItem item = self.offer->items[i];
        NSString *type = item.directory ? @"public.folder" : @"public.data";
        NSFilePromiseProvider *promise =
            [[NSFilePromiseProvider alloc] initWithFileType:type delegate:self];
        promise.userInfo = @{@"name": @(item.name), @"index": @(item.index)};
        NSDraggingItem *drag = [[NSDraggingItem alloc] initWithPasteboardWriter:promise];
        [drag setDraggingFrame:frame contents:icon];
        [items addObject:drag];
    }
    return items;
}

- (const char *)start {
    CGPoint point = CGPointMake(self.offer->x, self.offer->y);
    if (!NSApp.running || !AXIsProcessTrusted()) return "Finder drop requires Accessibility access";
    if (!finderAtPoint(point)) return "Drop files onto a Finder folder or the desktop";
    if (NSEvent.pressedMouseButtons || CGWarpMouseCursorPosition(point) != kCGErrorSuccess)
        return "File drop cancelled";

    // AppKit needs a view at the drop point, but the panel must not intercept the drop.
    CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
    NSRect rect = NSMakeRect(point.x - 1, top - point.y - 1, 2, 2);
    self.panel = [[NSPanel alloc] initWithContentRect:rect styleMask:NSWindowStyleMaskNonactivatingPanel
                                            backing:NSBackingStoreBuffered defer:NO];
    self.panel.opaque = NO;
    self.panel.backgroundColor = NSColor.clearColor;
    self.panel.hasShadow = NO;
    self.panel.ignoresMouseEvents = YES;
    [self.panel orderFrontRegardless];
    NSDraggingSession *session =
        [self.panel.contentView beginDraggingSessionWithItems:self.items
                                                       event:[self event:NSEventTypeLeftMouseDown]
                                                      source:self];
    session.animatesToStartingPositionsOnCancelOrFail = NO;
    return session ? NULL : "Could not start Finder drop";
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session
 sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return NSDragOperationCopy;
}

- (void)draggingSession:(NSDraggingSession *)session willBeginAtPoint:(NSPoint)point {
    // The button was released on the controller. Only send events to our own panel.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.panel) return;
        [NSApp postEvent:[self event:NSEventTypeLeftMouseDragged] atStart:NO];
        [NSApp postEvent:[self event:NSEventTypeLeftMouseUp] atStart:NO];
    });
}

- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point
              operation:(NSDragOperation)operation {
    [self.panel orderOut:nil];
    self.panel = nil;
    self.accepted = (operation & NSDragOperationCopy) != 0;
    dispatch_semaphore_signal(self.ended);
}

- (NSString *)filePromiseProvider:(NSFilePromiseProvider *)provider
                 fileNameForType:(NSString *)type {
    return provider.userInfo[@"name"];
}

- (NSOperationQueue *)operationQueueForFilePromiseProvider:(NSFilePromiseProvider *)provider {
    return self.writers;
}

- (BOOL)writeItem:(uint32_t)index toURL:(NSURL *)url error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    // Publish a complete item on the same volume, without replacing an existing file.
    NSURL *dir = [manager URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask
                        appropriateForURL:url create:YES error:error];
    if (!dir) return NO;
    NSURL *temp = [dir URLByAppendingPathComponent:url.lastPathComponent];
    BOOL ok = self.offer->write(self.offer->context, index, temp.fileSystemRepresentation)
        && [manager moveItemAtURL:temp toURL:url error:error];
    NSError *cleanup = nil;
    if (![manager removeItemAtURL:dir error:&cleanup])
        NSLog(@"[RustDesk] Cannot remove file drop staging folder (%ld)", (long)cleanup.code);
    return ok;
}

- (void)filePromiseProvider:(NSFilePromiseProvider *)provider writePromiseToURL:(NSURL *)url
          completionHandler:(void (^)(NSError *))completion {
    NSError *error = nil;
    [self.writes lock];
    uint32_t index = [provider.userInfo[@"index"] unsignedIntValue];
    if (!self.offer || self.failed || ![self writeItem:index toURL:url error:&error]) {
        self.failed = YES;
        if (!error) error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
    }
    self.completed++;
    [self.writes signal];
    [self.writes unlock];
    completion(error);
}

- (const char *)waitForPromises {
    const char *error = NULL;
    if (dispatch_semaphore_wait(self.ended, dispatch_time(DISPATCH_TIME_NOW, RDPromiseTimeout * NSEC_PER_SEC)))
        error = "Finder drop timed out";
    else if (!self.accepted)
        error = "File drop cancelled";

    // A promise can outlive the native drag. Never let it borrow Rust's reader after we return.
    [self.writes lock];
    while (!error && !self.failed && self.completed < self.offer->count) {
        NSUInteger before = self.completed;
        if (![self.writes waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:RDPromiseTimeout]]
            && before == self.completed)
            error = "Finder did not request the promised files";
    }
    if (self.failed) error = "Failed to write Finder drop";
    self.offer = NULL;
    [self.writes unlock];
    return error;
}

@end

const char *rd_finder_drop(const RDOffer *offer) {
    @autoreleasepool {
        RDFinderDrop *drop = [RDFinderDrop new];
        drop.offer = offer;
        drop.ended = dispatch_semaphore_create(0);
        drop.writes = [NSCondition new];
        drop.writers = [NSOperationQueue new];
        drop.writers.maxConcurrentOperationCount = 1;
        __block const char *error = NULL;
        dispatch_sync(dispatch_get_main_queue(), ^{
            error = [drop start];
        });
        if (!error) error = [drop waitForPromises];
        if (error) dispatch_async(dispatch_get_main_queue(), ^{
            [drop.panel orderOut:nil];
            drop.panel = nil;
        });
        return error;
    }
}
