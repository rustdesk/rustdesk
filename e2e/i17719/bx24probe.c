/* Grab the scanout of one CRTC through a given libdrmtap .so (dlopen, as RustDesk loads it) and
 * print the returned fourcc plus the pixel read in the middle of each SMPTE bar modetest draws. */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "drmtap.h"

#define SYM(n) __typeof__(&n) p_##n = (__typeof__(&n))dlsym(h, #n); if (!p_##n) { printf("missing %s\n", #n); return 2; }

int main(int argc, char **argv) {
    if (argc < 4) return 2;
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) { printf("dlopen: %s\n", dlerror()); return 2; }
    SYM(drmtap_version);
    SYM(drmtap_open);
    SYM(drmtap_close);
    SYM(drmtap_grab_mapped);
    SYM(drmtap_frame_release);
    SYM(drmtap_error);
    drmtap_config cfg;
    memset(&cfg, 0, sizeof cfg);
    cfg.device_path = argv[2];
    cfg.crtc_id = (uint32_t)atoi(argv[3]);
    drmtap_ctx *ctx = p_drmtap_open(&cfg);
    if (!ctx) { printf("v%x open failed\n", p_drmtap_version()); return 1; }
    drmtap_frame_info f;
    memset(&f, 0, sizeof f);
    int rc = p_drmtap_grab_mapped(ctx, &f);
    char cc[5] = {0};
    memcpy(cc, &f.format, 4);
    printf("v%06x rc=%d fourcc=%s %ux%u stride=%u", p_drmtap_version(), rc, rc ? "-" : cc, f.width, f.height, f.stride);
    if (rc) printf(" err=\"%s\"\n", p_drmtap_error(ctx));
    else {
        static const char *bars[7] = {"grey", "yellow", "cyan", "green", "magenta", "red", "blue"};
        const uint8_t *p = f.data;
        uint32_t y = f.height / 4;
        printf(" bars(as XRGB8888 R,G,B):");
        for (int i = 0; i < 7; i++) {
            uint32_t x = (uint32_t)((2 * i + 1) * (uint64_t)f.width / 14);
            const uint8_t *px = p + (size_t)y * f.stride + (size_t)x * 4;
            printf(" %s=%u,%u,%u", bars[i], px[2], px[1], px[0]);
        }
        printf("\n");
        if (argc > 4) {
            FILE *o = fopen(argv[4], "wb");
            if (o) {
                fprintf(o, "P6\n%u %u\n255\n", f.width, f.height);
                for (uint32_t yy = 0; yy < f.height; yy++)
                    for (uint32_t xx = 0; xx < f.width; xx++) {
                        const uint8_t *q = p + (size_t)yy * f.stride + (size_t)xx * 4;
                        uint8_t rgb[3] = {q[2], q[1], q[0]};
                        fwrite(rgb, 1, 3, o);
                    }
                fclose(o);
            }
        }
        p_drmtap_frame_release(ctx, &f);
    }
    p_drmtap_close(ctx);
    return rc ? 1 : 0;
}
