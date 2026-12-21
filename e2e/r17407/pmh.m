// Throwaway helper for the r17407 macOS privacy-mode reproduction (independent of RustDesk).
//   pmh displays                            online displays: bounds, gamma capacity, current transfer table
//   pmh vd <w> <h> <serial> <id-file>       keeps a CGVirtualDisplay alive until killed
//   pmh setmode <display-id> <w> <h>        switches a display to another mode of the same size class
//   pmh input                               local-input probe: HID-state mouse move + key, see if they pass
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(copy, nonatomic) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

static void displays(void) {
  CGDirectDisplayID ids[16];
  uint32_t n = 0;
  CGGetOnlineDisplayList(16, ids, &n);
  printf("online=%u\n", n);
  for (uint32_t i = 0; i < n; i++) {
    CGDirectDisplayID d = ids[i];
    CGRect b = CGDisplayBounds(d);
    uint32_t cap = CGDisplayGammaTableCapacity(d);
    char gamma[160] = "no-table";
    if (cap > 0) {
      float *r = calloc(cap, sizeof(float)), *g = calloc(cap, sizeof(float)), *bl = calloc(cap, sizeof(float));
      uint32_t samples = 0;
      CGError e = CGGetDisplayTransferByTable(d, cap, r, g, bl, &samples);
      if (e != kCGErrorSuccess) {
        snprintf(gamma, sizeof gamma, "read-error=%d", e);
      } else {
        float mx = 0;
        for (uint32_t k = 0; k < samples; k++) {
          mx = fmaxf(mx, fmaxf(r[k], fmaxf(g[k], bl[k])));
        }
        snprintf(gamma, sizeof gamma, "samples=%u max=%.3f last=%.3f %s", samples, mx,
                 samples ? r[samples - 1] : -1.0f, mx <= 0.01f ? "BLACK" : "normal");
      }
      free(r);
      free(g);
      free(bl);
    }
    CFUUIDRef u = CGDisplayCreateUUIDFromDisplayID(d);
    printf("display id=%u%s builtin=%d vendor=0x%x model=0x%x serial=%u bounds=%.0fx%.0f@%.0f,%.0f "
           "active=%d mirror=%d uuid=%s gamma_capacity=%u gamma=%s\n",
           d, d == CGMainDisplayID() ? " main" : "", CGDisplayIsBuiltin(d), CGDisplayVendorNumber(d),
           CGDisplayModelNumber(d), CGDisplaySerialNumber(d), b.size.width, b.size.height,
           b.origin.x, b.origin.y, CGDisplayIsActive(d), CGDisplayIsInMirrorSet(d), u ? "yes" : "NONE",
           cap, gamma);
    if (u) CFRelease(u);
  }
}

static int vd(unsigned int w, unsigned int h, unsigned int serial, const char *idFile) {
  CGVirtualDisplayDescriptor *d = [[CGVirtualDisplayDescriptor alloc] init];
  d.queue = dispatch_get_main_queue();
  d.name = @"r17407 virtual display";
  d.maxPixelsWide = w;
  d.maxPixelsHigh = h;
  d.sizeInMillimeters = CGSizeMake(w * 0.2646, h * 0.2646);
  d.serialNum = serial;
  d.productID = 0x1740;
  d.vendorID = 0x1740;
  d.terminationHandler = ^(id a, id b) {
    fprintf(stderr, "virtual display terminated\n");
    exit(3);
  };
  CGVirtualDisplay *display = [[CGVirtualDisplay alloc] initWithDescriptor:d];
  if (!display || display.displayID == 0) {
    fprintf(stderr, "CGVirtualDisplay init failed\n");
    return 1;
  }
  CGVirtualDisplaySettings *s = [[CGVirtualDisplaySettings alloc] init];
  s.hiDPI = 0;
  s.modes = @[
    [[CGVirtualDisplayMode alloc] initWithWidth:w height:h refreshRate:60],
    [[CGVirtualDisplayMode alloc] initWithWidth:w * 3 / 4 height:h * 3 / 4 refreshRate:60],
  ];
  if (![display applySettings:s]) {
    fprintf(stderr, "applySettings failed\n");
    return 2;
  }
  FILE *f = fopen(idFile, "w");
  fprintf(f, "%u\n", display.displayID);
  fclose(f);
  printf("virtual display %u (%ux%u)\n", display.displayID, w, h);
  fflush(stdout);
  CFRunLoopRun();
  return 0;
}

static int set_mode(CGDirectDisplayID d, unsigned int w, unsigned int h) {
  CFArrayRef modes = CGDisplayCopyAllDisplayModes(d, NULL);
  if (!modes) {
    fprintf(stderr, "no modes\n");
    return 1;
  }
  CGDisplayModeRef pick = NULL;
  for (CFIndex i = 0; i < CFArrayGetCount(modes); i++) {
    CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
    printf("mode %zux%zu\n", CGDisplayModeGetWidth(m), CGDisplayModeGetHeight(m));
    if (!pick && CGDisplayModeGetWidth(m) == w && CGDisplayModeGetHeight(m) == h) pick = m;
  }
  if (!pick) {
    fprintf(stderr, "mode %ux%u not found\n", w, h);
    CFRelease(modes);
    return 1;
  }
  CGDisplayConfigRef c;
  CGError e = CGBeginDisplayConfiguration(&c);
  if (e == kCGErrorSuccess) e = CGConfigureDisplayWithDisplayMode(c, d, pick, NULL);
  if (e == kCGErrorSuccess) e = CGCompleteDisplayConfiguration(c, kCGConfigureForSession);
  CFRelease(modes);
  printf("setmode %u -> %ux%u: %d\n", d, w, h, e);
  return e == kCGErrorSuccess ? 0 : 1;
}

static CGPoint pointer(void) {
  CGEventRef ev = CGEventCreate(NULL);
  CGPoint p = CGEventGetLocation(ev);
  CFRelease(ev);
  return p;
}

static int g_keys = 0;
static CGEventRef tapCb(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
  if ((type == kCGEventKeyDown || type == kCGEventKeyUp) &&
      CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == 113) {
    g_keys++;
  }
  return event;
}

// A local keyboard or mouse event as RustDesk's privacy-mode tap sees it: posted at the HID tap
// from a HIDSystemState source, without enigo's user data. Prints whether it passed.
static void input(void) {
  CGWarpMouseCursorPosition(CGPointMake(100, 100));
  CGAssociateMouseAndMouseCursorPosition(true);
  usleep(700000);
  CGPoint before = pointer();
  CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
  CGEventRef mv = CGEventCreateMouseEvent(src, kCGEventMouseMoved, CGPointMake(300, 260), kCGMouseButtonLeft);
  CGEventPost(kCGHIDEventTap, mv);
  CFRelease(mv);
  usleep(400000);
  CGPoint after = pointer();
  bool moved = fabs(after.x - 300) < 2 && fabs(after.y - 260) < 2;

  CGEventMask mask = CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp);
  CFMachPortRef tap = CGEventTapCreate(kCGSessionEventTap, kCGTailAppendEventTap, kCGEventTapOptionListenOnly,
                                       mask, tapCb, NULL);
  if (tap) {
    CFRunLoopSourceRef s = CFMachPortCreateRunLoopSource(NULL, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), s, kCFRunLoopCommonModes);
    CGEventTapEnable(tap, true);
  }
  for (int down = 1; down >= 0; down--) {
    CGEventRef k = CGEventCreateKeyboardEvent(src, 113 /* F15 */, down);
    CGEventPost(kCGHIDEventTap, k);
    CFRelease(k);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
  }
  CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
  CFRelease(src);
  printf("input mouse=%s (before %.0f,%.0f after %.0f,%.0f) key=%s (%d of 2 F15 events seen%s)\n",
         moved ? "PASSES" : "BLOCKED", before.x, before.y, after.x, after.y,
         g_keys == 2 ? "PASSES" : g_keys == 0 ? "BLOCKED" : "PARTIAL", g_keys, tap ? "" : ", tap failed");
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc == 2 && strcmp(argv[1], "displays") == 0) {
      displays();
      return 0;
    }
    if (argc == 6 && strcmp(argv[1], "vd") == 0)
      return vd(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), argv[5]);
    if (argc == 5 && strcmp(argv[1], "setmode") == 0) return set_mode(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]));
    if (argc == 2 && strcmp(argv[1], "input") == 0) {
      input();
      return 0;
    }
    fprintf(stderr, "usage: see the header of pmh.m\n");
    return 64;
  }
}
