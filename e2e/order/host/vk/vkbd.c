#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <time.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
#include "vk.h"
#include "vp.h"

static struct wl_seat *seat;
static struct zwp_virtual_keyboard_manager_v1 *mgr;
static struct zwlr_virtual_pointer_manager_v1 *pmgr;

static void reg_global(void *d, struct wl_registry *r, uint32_t name, const char *iface, uint32_t ver) {
  if (!strcmp(iface, wl_seat_interface.name) && !seat)
    seat = wl_registry_bind(r, name, &wl_seat_interface, 1);
  else if (!strcmp(iface, zwp_virtual_keyboard_manager_v1_interface.name))
    mgr = wl_registry_bind(r, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
  else if (!strcmp(iface, zwlr_virtual_pointer_manager_v1_interface.name))
    pmgr = wl_registry_bind(r, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t name) {}
static const struct wl_registry_listener rl = {reg_global, reg_remove};

static uint32_t now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

int main(void) {
  struct wl_display *dpy = wl_display_connect(NULL);
  if (!dpy) { fprintf(stderr, "no display\n"); return 1; }
  struct wl_registry *reg = wl_display_get_registry(dpy);
  wl_registry_add_listener(reg, &rl, NULL);
  wl_display_roundtrip(dpy);
  if (!seat || !mgr || !pmgr) { fprintf(stderr, "missing globals\n"); return 1; }
  struct zwp_virtual_keyboard_v1 *kb = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(mgr, seat);
  struct xkb_context *ctx = xkb_context_new(0);
  struct xkb_rule_names names = {"evdev", "pc105", "us", "", ""};
  struct xkb_keymap *km = xkb_keymap_new_from_names(ctx, &names, 0);
  if (!km) { fprintf(stderr, "no keymap\n"); return 1; }
  char *s = xkb_keymap_get_as_string(km, XKB_KEYMAP_FORMAT_TEXT_V1);
  size_t n = strlen(s) + 1;
  int fd = memfd_create("keymap", 0);
  if (write(fd, s, n) != (ssize_t)n) return 1;
  zwp_virtual_keyboard_v1_keymap(kb, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, n);
  struct xkb_state *st = xkb_state_new(km);
  struct zwlr_virtual_pointer_v1 *ptr = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(pmgr, seat);
  wl_display_roundtrip(dpy);
  printf("ready\n");
  fflush(stdout);
  char line[64];
  while (fgets(line, sizeof line, stdin)) {
    char op;
    int v, y;
    if (sscanf(line, " m %d %d", &v, &y) == 2) {
      zwlr_virtual_pointer_v1_motion_absolute(ptr, now_ms(), v, y, 1600, 1000);
      zwlr_virtual_pointer_v1_frame(ptr);
      wl_display_roundtrip(dpy);
      continue;
    }
    if (sscanf(line, " %c %d", &op, &v) != 2) continue;
    if (op == 's') { usleep(v * 1000); continue; }
    int dirs[2], cnt = 0;
    if (op == 'd' || op == 't') dirs[cnt++] = 1;
    if (op == 'u' || op == 't') dirs[cnt++] = 0;
    for (int i = 0; i < cnt; i++) {
      int down = dirs[i];
      zwp_virtual_keyboard_v1_key(kb, now_ms(), v, down ? WL_KEYBOARD_KEY_STATE_PRESSED : WL_KEYBOARD_KEY_STATE_RELEASED);
      xkb_state_update_key(st, v + 8, down ? XKB_KEY_DOWN : XKB_KEY_UP);
      zwp_virtual_keyboard_v1_modifiers(kb,
          xkb_state_serialize_mods(st, XKB_STATE_MODS_DEPRESSED),
          xkb_state_serialize_mods(st, XKB_STATE_MODS_LATCHED),
          xkb_state_serialize_mods(st, XKB_STATE_MODS_LOCKED),
          xkb_state_serialize_layout(st, XKB_STATE_LAYOUT_EFFECTIVE));
      wl_display_roundtrip(dpy);
      if (cnt == 2 && i == 0) usleep(40000);
    }
  }
  return 0;
}
