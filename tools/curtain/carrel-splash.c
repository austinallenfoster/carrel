/*
 * carrel-splash: Haint Blue's startup picture (the logo on paper) on a Mac's screen as soon
 * as the Intel graphics driver has it, and the backlight curtain lifted on it.
 *
 * The backlight is off from before the graphics driver loads (carrel-curtain, in the startup
 * image), so the strip of undrawn memory its takeover uncovers is never seen. The boot screen
 * (Plymouth) can't draw on these Macs (its DRM renderer finds no lit output and gives up), so
 * without this the first frame over the whole screen is sway's, three seconds later, and the
 * screen stays dark till then. This draws that same picture (the one sway starts on, made by
 * carrel-boot-screen at this screen's size: /boot/grub/carrel/logo-screen.rgb) the moment the
 * driver has found the built-in screen, then lifts the curtain on it.
 *
 * It runs from the installed system, first thing (carrel-splash.service), not from the
 * startup image: on these Macs the startup image is over within twenty milliseconds of the
 * driver starting (measured: 17 ms on a 2015 11" Air, 9 ms on a 2017 13"), long before the
 * driver has found the screen, and a program left running there loses /dev, /sys and /run at
 * the switch (1.58-1.61: nothing drawn, or the logo drawn at the driver's lowest brightness
 * and never lifted).
 *
 * Then it closes its frame (DRM_IOCTL_MODE_CLOSEFB: the picture stays on the screen, owned by
 * the driver, until sway's first frame replaces it) and exits.
 *
 * The brightness it lifts to is the one Linux saved at the last shut down (carrel-backlight
 * keeps it in GRUB's environment, which puts it on the kernel's command line as
 * carrel.brightness=N), so there's no second change; else the firmware's.
 *
 *   carrel-splash [--force] [PICTURE]   PICTURE: raw "w h" (two little-endian uint32) then RGB
 * Only on Intel's graphics (the card whose driver is i915), on the built-in screen, at its own
 * size. Anything that doesn't fit (no picture, another size, no screen in time) and it does
 * nothing: the curtain then lifts on sway's first frame, as before.
 * carrel.splash=force on the command line, or --force (tests, in QEMU): any graphics, no
 * curtain to lift.
 */
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <drm/drm.h>
#include <drm/drm_mode.h>

#define BACKLIGHT "/sys/class/backlight/intel_backlight"

static int forced;   /* carrel.splash=force */
static int kmsg = -1;

__attribute__((format(printf, 1, 2))) static void say(const char *fmt, ...)
{
    char msg[300], line[400];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    fprintf(stderr, "carrel-splash: %s\n", msg);
    /* The kernel's log, opened once at the start: still there after the switch to the
     * installed system, when this program's own /dev (the startup image's) is gone. */
    if (kmsg < 0) kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (kmsg >= 0) {
        int n = snprintf(line, sizeof line, "<6>carrel-splash: %s\n", msg);
        if (n > 0) (void)!write(kmsg, line, (size_t)n);
    }
}

static void nap_ms(long ms)
{
    struct timespec t = {ms / 1000, (ms % 1000) * 1000000L};
    nanosleep(&t, NULL);
}

static int xioctl(int fd, unsigned long req, void *arg)
{
    int r;
    do r = ioctl(fd, req, arg); while (r == -1 && (errno == EINTR || errno == EAGAIN));
    return r;
}

static long read_long(const char *path)
{
    char buf[64];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    return strtol(buf, NULL, 10);
}

static void write_long(const char *path, long v)
{
    char buf[32];
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return;
    int n = snprintf(buf, sizeof buf, "%ld\n", v);
    (void)!write(fd, buf, (size_t)n);
    close(fd);
}

static char cmdline[4096];

/* A value from the kernel's command line (name=VALUE), or NULL. */
static const char *arg(const char *name)
{
    size_t n = strlen(name);
    for (char *p = cmdline; (p = strstr(p, name)) != NULL; p += n)
        if ((p == cmdline || p[-1] == ' ') && p[n] == '=') return p + n + 1;
    return NULL;
}

/* A number from the curtain's note (/run/carrel-curtain: duty=N, max=M), or -1. */
static long note(const char *key)
{
    char buf[256], k[16];
    int fd = open("/run/carrel-curtain", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    snprintf(k, sizeof k, "%s=", key);
    char *d = strstr(buf, k);
    return d ? strtol(d + strlen(k), NULL, 10) : -1;
}

/* The curtain up, in a quick ease-out: to the brightness Linux saved at the last shut down
 * (carrel.brightness), else the firmware's (in this backlight's steps). */
static void lift(void)
{
    for (int i = 0; i < 200 && access(BACKLIGHT "/brightness", W_OK) != 0; i++) nap_ms(10);
    long max = read_long(BACKLIGHT "/max_brightness");
    if (max <= 0) {
        say("no backlight to lift the curtain with: carrel-backlight will");
        return;
    }
    const char *saved = arg("carrel.brightness");
    long want = saved ? strtol(saved, NULL, 10) : -1, from = saved ? 1 : 0;
    if (want <= 0 || want > max) {
        long duty = note("duty"), pmax = note("max");
        want = duty;
        if (duty > 0 && pmax > 0 && pmax != max) want = duty * max / pmax;
        from = 0;
    }
    if (want <= 0 || want > max) want = max * 3 / 4;
    if (want < max / 20) want = max / 20;   /* never nearly dark, as systemd-backlight */
    for (int i = 1; i <= 10; i++) {
        long t = 1000 - (1000 - i * 100) * (1000 - i * 100) / 1000;
        write_long(BACKLIGHT "/brightness", want * t / 1000);
        nap_ms(20);
    }
    write_long(BACKLIGHT "/brightness", want);
    say("curtain lifted, up to %ld of %ld (%s)", want, max, from ? "saved at the last shut down" : "the firmware's");
    int fd = open("/run/carrel-splash-shown", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd >= 0) close(fd);
}

static long now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

/* Intel's card (driver i915; any card with carrel.splash=force), if its node is there yet:
 * -1 if not. SEEN names the other cards found (for the log). */
static char seen[160];

static int open_card(void)
{
    for (int n = 0; n < 8; n++) {
        char path[32], name[32] = "";
        snprintf(path, sizeof path, "/dev/dri/card%d", n);
        int fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        struct drm_version v = {.name_len = sizeof name - 1, .name = name};
        int ok = xioctl(fd, DRM_IOCTL_VERSION, &v) == 0;
        if (ok && (forced || strcmp(name, "i915") == 0)) return fd;
        if (!strstr(seen, path)) {
            size_t l = strlen(seen);
            snprintf(seen + l, sizeof seen - l, "%s%s %s", l ? ", " : "", path, ok ? name : "(no name)");
        }
        close(fd);   /* the firmware's simple frame buffer, say: not the one to draw on */
    }
    return -1;
}

/* The built-in screen (the connected eDP or LVDS connector, else the first connected one),
 * its preferred mode and a controller for it: 1 once the driver has found it, else 0. */
struct screen {
    uint32_t conn_id, crtc_id;
    struct drm_mode_modeinfo mode;
};

static int find_screen(int fd, struct screen *sc)
{
    static uint32_t conns[32], crtcs[32], encs[32], fbs[32];
    struct drm_mode_card_res res = {0};
    if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0 || !res.count_connectors || !res.count_crtcs) return 0;
    if (res.count_connectors > 32 || res.count_crtcs > 32 || res.count_encoders > 32 || res.count_fbs > 32) return 0;
    res.connector_id_ptr = (uintptr_t)conns;
    res.crtc_id_ptr = (uintptr_t)crtcs;
    res.encoder_id_ptr = (uintptr_t)encs;
    res.fb_id_ptr = (uintptr_t)fbs;
    if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0) return 0;

    uint32_t enc_id = 0, best = 0;
    for (uint32_t i = 0; i < res.count_connectors; i++) {
        struct drm_mode_get_connector c = {.connector_id = conns[i]};
        if (xioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) != 0 || c.connection != 1 || !c.count_modes) continue;
        uint32_t rank = (c.connector_type == DRM_MODE_CONNECTOR_eDP || c.connector_type == DRM_MODE_CONNECTOR_LVDS) ? 2 : 1;
        if (rank <= best) continue;
        struct drm_mode_modeinfo *modes = calloc(c.count_modes, sizeof *modes);
        uint32_t ne = c.count_encoders;
        uint32_t *ce = calloc(ne ? ne : 1, 4);
        struct drm_mode_get_connector c2 = {.connector_id = conns[i], .count_modes = c.count_modes,
            .modes_ptr = (uintptr_t)modes, .count_encoders = ne, .encoders_ptr = (uintptr_t)ce};
        if (modes && ce && xioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c2) == 0 && c2.count_modes) {
            uint32_t m = 0;
            for (uint32_t k = 0; k < c2.count_modes && k < c.count_modes; k++)
                if (modes[k].type & DRM_MODE_TYPE_PREFERRED) { m = k; break; }
            sc->mode = modes[m];
            sc->conn_id = conns[i];
            enc_id = c2.encoder_id ? c2.encoder_id : (ne ? ce[0] : 0);
            best = rank;
        }
        free(modes);
        free(ce);
    }
    if (!sc->conn_id) return 0;

    /* Its controller: the one driving it now (the firmware's), else one it can use. */
    sc->crtc_id = 0;
    struct drm_mode_get_encoder enc = {.encoder_id = enc_id};
    if (enc_id && xioctl(fd, DRM_IOCTL_MODE_GETENCODER, &enc) == 0) {
        sc->crtc_id = enc.crtc_id;
        for (uint32_t i = 0; !sc->crtc_id && i < res.count_crtcs; i++)
            if (enc.possible_crtcs & (1u << i)) sc->crtc_id = crtcs[i];
    }
    if (!sc->crtc_id) sc->crtc_id = crtcs[0];
    return 1;
}

int main(int argc, char **argv)
{
    int argi = 1;
    if (argc > argi && strcmp(argv[argi], "--force") == 0) { forced = 1; argi++; }   /* tests */
    const char *picture = argc > argi ? argv[argi] : "/boot/grub/carrel/logo-screen.rgb";
    kmsg = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    int cf = open("/proc/cmdline", O_RDONLY | O_CLOEXEC);
    if (cf >= 0) {
        ssize_t n = read(cf, cmdline, sizeof cmdline - 1);
        if (n > 0) cmdline[n] = 0;
        close(cf);
    }
    for (char *p = cmdline; *p; p++) if (*p == '\n') *p = ' ';
    const char *mode_arg = arg("carrel.splash");
    forced = forced || (mode_arg && strncmp(mode_arg, "force", 5) == 0);

    /* The picture first: nothing to wait for without one. */
    int pf = open(picture, O_RDONLY | O_CLOEXEC);
    struct stat st;
    uint32_t hdr[2];
    if (pf < 0 || fstat(pf, &st) != 0 || read(pf, hdr, sizeof hdr) != (ssize_t)sizeof hdr) {
        say("no startup picture (%s): the curtain lifts on sway's first frame", picture);
        return 0;
    }
    uint32_t pw = hdr[0], ph = hdr[1];
    if (pw < 320 || ph < 200 || pw > 8192 || ph > 8192 || (off_t)(8 + (size_t)pw * ph * 3) > st.st_size) {
        say("the startup picture's size doesn't make sense (%ux%u)", pw, ph);
        return 0;
    }
    unsigned char *rgb = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, pf, 0);
    close(pf);
    if (rgb == MAP_FAILED) {
        say("couldn't read the startup picture (%s)", strerror(errno));
        return 0;
    }
    rgb += 8;

    /* The graphics driver's card and its built-in screen, once it has them: the screen comes a
     * little after the card (1.58-1.61 looked once, too soon: "no connected screen"). Up to
     * three seconds; sway's first frame lifts the curtain otherwise. */
    long t0 = now_ms(), card_ms = -1;
    int fd = -1, found = 0;
    struct screen sc = {0};
    while (now_ms() - t0 < 3000) {
        if (fd < 0 && (fd = open_card()) >= 0) {
            card_ms = now_ms() - t0;
            (void)xioctl(fd, DRM_IOCTL_SET_MASTER, NULL);
        }
        if (fd >= 0 && (found = find_screen(fd, &sc))) break;
        nap_ms(10);
    }
    if (fd < 0) {
        say("no Intel graphics card in 3 seconds (%s): nothing drawn", seen[0] ? seen : "no cards at all");
        return 0;
    }
    if (!found) {
        say("the graphics driver found no screen in 3 seconds (its card after %ld ms): nothing drawn", card_ms);
        return 0;
    }
    long screen_ms = now_ms() - t0;
    struct drm_mode_modeinfo mode = sc.mode;
    uint32_t conn_id = sc.conn_id, crtc_id = sc.crtc_id;
    if (mode.hdisplay != pw || mode.vdisplay != ph) {
        say("the startup picture is %ux%u, the screen %ux%u: nothing drawn", pw, ph, (unsigned)mode.hdisplay, (unsigned)mode.vdisplay);
        return 0;
    }

    /* The picture in a buffer of its own. */
    struct drm_mode_create_dumb cd = {.width = pw, .height = ph, .bpp = 32};
    if (xioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) != 0) {
        say("couldn't make a buffer (%s)", strerror(errno));
        return 0;
    }
    struct drm_mode_fb_cmd fbc = {.width = pw, .height = ph, .pitch = cd.pitch, .bpp = 32, .depth = 24, .handle = cd.handle};
    if (xioctl(fd, DRM_IOCTL_MODE_ADDFB, &fbc) != 0) {
        say("couldn't make a frame (%s)", strerror(errno));
        return 0;
    }
    struct drm_mode_map_dumb md = {.handle = cd.handle};
    unsigned char *px = MAP_FAILED;
    if (xioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &md) == 0)
        px = mmap(NULL, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, md.offset);
    if (px == MAP_FAILED) {
        say("couldn't draw into the frame (%s)", strerror(errno));
        return 0;
    }
    for (uint32_t y = 0; y < ph; y++) {
        uint32_t *row = (uint32_t *)(px + (size_t)y * cd.pitch);
        const unsigned char *s = rgb + (size_t)y * pw * 3;
        for (uint32_t x = 0; x < pw; x++, s += 3)
            row[x] = 0xFF000000u | ((uint32_t)s[0] << 16) | ((uint32_t)s[1] << 8) | s[2];   /* XRGB8888 */
    }

    /* On the screen. */
    struct drm_mode_crtc set = {.crtc_id = crtc_id, .fb_id = fbc.fb_id, .set_connectors_ptr = (uintptr_t)&conn_id,
                                .count_connectors = 1, .mode = mode, .mode_valid = 1};
    if (xioctl(fd, DRM_IOCTL_MODE_SETCRTC, &set) != 0) {
        say("couldn't show the startup picture (%s): the curtain lifts on sway's first frame", strerror(errno));
        return 0;
    }
    nap_ms(20);   /* the next vertical blank: the picture is what the panel shows */
    say("startup picture on screen (%ux%u; the driver's card after %ld ms, its screen after %ld)%s",
        pw, ph, card_ms, screen_ms, forced ? " (forced)" : "");
    if (!forced && access("/run/carrel-curtain", F_OK) == 0) lift();

    /* The frame to the driver: the picture stays on the screen until sway's first frame
     * replaces it, with nothing of ours left running. (Without CLOSEFB, closing would take the
     * picture off the screen: then this stays, until something else is on it, up to a minute.) */
    struct drm_mode_closefb cl = {.fb_id = fbc.fb_id};
    if (xioctl(fd, DRM_IOCTL_MODE_CLOSEFB, &cl) == 0) {
        close(fd);
        return 0;
    }
    (void)xioctl(fd, DRM_IOCTL_DROP_MASTER, NULL);
    for (int i = 0; i < 1200; i++) {
        struct drm_mode_crtc now = {.crtc_id = crtc_id};
        if (xioctl(fd, DRM_IOCTL_MODE_GETCRTC, &now) == 0 && now.fb_id != fbc.fb_id) break;
        nap_ms(50);
    }
    return 0;
}
