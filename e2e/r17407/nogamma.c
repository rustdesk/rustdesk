// Test double, loaded into `RustDesk --server` with DYLD_INSERT_LIBRARIES: makes chosen displays
// report no gamma table, as displays without one (the case macos.mm skips or rejects) do.
//   R17407_NO_GAMMA=vendor  only displays with vendor 0x1740 (the harness's CGVirtualDisplays)
//   R17407_NO_GAMMA=all     every display
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t r17407_capacity(CGDirectDisplayID display) {
  const char *mode = getenv("R17407_NO_GAMMA");
  if (mode && (strcmp(mode, "all") == 0 || (strcmp(mode, "vendor") == 0 && CGDisplayVendorNumber(display) == 0x1740))) {
    return 0;
  }
  return CGDisplayGammaTableCapacity(display);
}

__attribute__((used)) static struct {
  const void *replacement;
  const void *replacee;
} r17407_interpose __attribute__((section("__DATA,__interpose"))) = {
    (const void *)(unsigned long)&r17407_capacity,
    (const void *)(unsigned long)&CGDisplayGammaTableCapacity,
};

// Child processes (system tools are arm64e and refuse an arm64 insert) must not inherit it.
__attribute__((constructor)) static void r17407_loaded(void) {
  unsetenv("DYLD_INSERT_LIBRARIES");
  fprintf(stderr, "r17407 nogamma test double loaded, R17407_NO_GAMMA=%s\n", getenv("R17407_NO_GAMMA") ?: "(unset)");
}
