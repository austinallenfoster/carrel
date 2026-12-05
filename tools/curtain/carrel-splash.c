/*
 * carrel-splash: Haint Blue's startup picture (the logo on paper) on a Mac's screen as soon
 * as the Intel graphics driver is up, and the backlight curtain lifted on it.
 *
 * The backlight is off from before the graphics driver loads (carrel-curtain), so the strip of
 * undrawn memory its takeover uncovers is never seen. The boot screen (Plymouth) can't draw on
 * these Macs (its DRM renderer finds no lit output and gives up), so until 1.58 the first frame
 * over the whole screen was sway's, three seconds later, and the screen stayed dark till then.
 * This draws that same picture (the one sway starts on: /boot/grub/carrel/logo-screen.rgb.gz,
 * made by carrel-boot-screen at this screen's size, put in the startup image by the
 * carrel-graphics hook) the moment the driver is ready, then lifts the curtain on it, to the
 * firmware's brightness (carrel-backlight takes it to the saved one once Linux is running).
 *
 * It stays (not the display's master: sway takes the screen over as usual) until something
 * else is on the screen, then goes; its picture goes with it.
 *
 * Started from scripts/init-top/carrel-curtain after a curtain, in the background:
 *   carrel-splash [PICTURE]       PICTURE: raw "w h" (two little-endian uint32) then RGB rows
 * Nothing at all if anything doesn't fit (no picture, a size that isn't the screen's, the
 * display taken): the curtain then lifts on sway's first frame, as before.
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

#define CARD "/dev/dri/card0"
#define BACKLIGHT "/sys/class/backlight/intel_backlight"

__attribute__((format(printf, 1, 2))) static void say(const char *fmt, ...)
{
    char msg[300], line[400];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    fprintf(stderr, "carrel-splash: %s\n", msg);
    int fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        int n = snprintf(line, sizeof line, "<6>carrel-splash: %s\n", msg);
        if (n > 0) (void)!write(fd, line, (size_t)n);
        close(fd);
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

/* The firmware's brightness, from the curtain's note (/run/carrel-curtain: duty=N). */
static long firmware_duty(void)
{
    char buf[256];
    int fd = open("/run/carrel-curtain", O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    char *d = strstr(buf, "duty=");
    return d ? strtol(d + 5, NULL, 10) : -1;
}

/* The curtain up, in a quick ease-out to the firmware's brightness. */
static void lift(void)
{
    long want = firmware_duty();
    for (int i = 0; i < 200 && access(BACKLIGHT "/brightness", W_OK) != 0; i++) nap_ms(10);
    long max = read_long(BACKLIGHT "/max_brightness");
    if (max <= 0) {
        say("no backlight to lift the curtain with: carrel-backlight will");
        return;
    }
    if (want <= 0 || want > max) want = max * 3 / 4;
    if (want < max / 20) want = max / 20;
    for (int i = 1; i <= 10; i++) {
        long t = 1000 - (1000 - i * 100) * (1000 - i * 100) / 1000;
        write_long(BACKLIGHT "/brightness", want * t / 1000);
        nap_ms(20);
    }
    write_long(BACKLIGHT "/brightness", want);
    int fd = open("/run/carrel-splash-shown", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd >= 0) close(fd);
}

int main(int argc, char **argv)
{
    const char *picture = argc > 1 ? argv[1] : "/usr/share/carrel/splash.rgb";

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
    if (rgb == MAP_FAILED) return 0;
    rgb += 8;

    /* The graphics driver: its card appears once it's ready (up to 15 seconds). */
    int fd = -1;
    for (int i = 0; i < 1500 && fd < 0; i++) {
        fd = open(CARD, O_RDWR | O_CLOEXEC);
        if (fd < 0) nap_ms(10);
    }
    if (fd < 0) {
        say("no graphics card (%s): nothing drawn", CARD);
        return 0;
    }
    (void)xioctl(fd, DRM_IOCTL_SET_MASTER, NULL);

    /* The built-in screen: the connected eDP (or LVDS) connector, else the first connected. */
    struct drm_mode_card_res res = {0};
    if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0 || !res.count_connectors || !res.count_crtcs) {
        say("the card has no screens");
        return 0;
    }
    uint32_t *conns = calloc(res.count_connectors, 4), *crtcs = calloc(res.count_crtcs, 4);
    uint32_t *encs = calloc(res.count_encoders ? res.count_encoders : 1, 4);
    uint32_t *fbs = calloc(res.count_fbs ? res.count_fbs : 1, 4);
    res.connector_id_ptr = (uintptr_t)conns;
    res.crtc_id_ptr = (uintptr_t)crtcs;
    res.encoder_id_ptr = (uintptr_t)encs;
    res.fb_id_ptr = (uintptr_t)fbs;
    if (xioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0) return 0;

    uint32_t conn_id = 0, enc_id = 0, best = 0;
    struct drm_mode_modeinfo mode = {0};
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
        if (xioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c2) == 0 && c2.count_modes) {
            uint32_t m = 0;
            for (uint32_t k = 0; k < c2.count_modes && k < c.count_modes; k++)
                if (modes[k].type & DRM_MODE_TYPE_PREFERRED) { m = k; break; }
            mode = modes[m];
            conn_id = conns[i];
            enc_id = c2.encoder_id ? c2.encoder_id : (ne ? ce[0] : 0);
            best = rank;
        }
        free(modes);
        free(ce);
    }
    if (!conn_id) {
        say("no connected screen");
        return 0;
    }
    if (mode.hdisplay != pw || mode.vdisplay != ph) {
        say("the startup picture is %ux%u, the screen %ux%u: nothing drawn", pw, ph, (unsigned)mode.hdisplay, (unsigned)mode.vdisplay);
        return 0;
    }

    /* Its controller: the one driving it now (the firmware's), else one it can use. */
    uint32_t crtc_id = 0;
    struct drm_mode_get_encoder enc = {.encoder_id = enc_id};
    if (enc_id && xioctl(fd, DRM_IOCTL_MODE_GETENCODER, &enc) == 0) {
        crtc_id = enc.crtc_id;
        for (uint32_t i = 0; !crtc_id && i < res.count_crtcs; i++)
            if (enc.possible_crtcs & (1u << i)) crtc_id = crtcs[i];
    }
    if (!crtc_id) crtc_id = crtcs[0];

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
    if (xioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &md) != 0) return 0;
    unsigned char *px = mmap(NULL, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, md.offset);
    if (px == MAP_FAILED) return 0;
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
    say("startup picture on screen (%ux%u): lifting the curtain", pw, ph);
    lift();
    (void)xioctl(fd, DRM_IOCTL_DROP_MASTER, NULL);   /* sway (or the boot screen) takes over as usual */

    /* Until something else is on the screen (sway's first frame), up to three minutes: the
     * picture lives as long as this does. */
    for (int i = 0; i < 3600; i++) {
        struct drm_mode_crtc now = {.crtc_id = crtc_id};
        if (xioctl(fd, DRM_IOCTL_MODE_GETCRTC, &now) == 0 && now.fb_id != fbc.fb_id) break;
        nap_ms(50);
    }
    return 0;
}
