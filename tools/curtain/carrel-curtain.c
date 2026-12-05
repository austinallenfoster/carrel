/*
 * carrel-curtain: the screen's backlight off while the Intel graphics driver (i915) takes the
 * screen over from the Mac's firmware, so what that takeover uncovers isn't seen.
 *
 * At the takeover the picture jumps sideways and uncovers a strip of graphics memory that
 * nothing drew: old screen text after a restart, random static after a cold start. Nothing
 * Haint Blue draws can cover it (it's outside the picture), so the backlight is off instead:
 * the startup image runs this before udev loads i915 (scripts/init-top/carrel-curtain), i915
 * keeps the brightness it finds, and carrel-backlight fades the screen up on the Haint Blue
 * logo once Linux is running (from /run/carrel-curtain, which this writes, if no brightness
 * was saved before).
 *
 * The backlight's brightness is the duty cycle of its PWM, in the graphics registers (BAR 0 of
 * 0000:00:02.0). Since Haswell the PCH's: BLC_PWM_PCH_CTL2 (0xC8254), its low 16 bits; or
 * (Sandy/Ivy Bridge, and a Haswell left in CPU mode by the firmware) the CPU's: BLC_PWM_CPU_CTL
 * (0x48254), as i915 itself decides (lpt_setup_backlight / pch_setup_backlight).
 *
 *   carrel-curtain              the curtain: only with "splash" on the kernel's command line,
 *                               Intel graphics, no gmux (Macs with two GPUs), normal polarity
 *   carrel-curtain --show       the registers, and what it would do
 *   carrel-curtain --blink N    off for N seconds, then back as it was (to check, by eye)
 *   carrel-curtain --restore    the safety net: back to the firmware's brightness (from
 *                               /run/carrel-curtain) if the screen is still dark, for when
 *                               Linux's own backlight never came up to fade it in
 *
 * Built static by tools/build-deb.sh (the startup image has no Python). CARREL_CURTAIN_ROOT
 * moves /sys, /proc and /run under another directory (for tests: a plain file as BAR 0).
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define BLC_PWM_CPU_CTL2 0x48250u
#define BLC_PWM_CPU_CTL 0x48254u
#define BLC_PWM_PCH_CTL1 0xC8250u
#define BLC_PWM_PCH_CTL2 0xC8254u
#define BLM_PWM_ENABLE (1u << 31)
#define BLM_PCH_PWM_ENABLE (1u << 31)
#define BLM_PCH_OVERRIDE_ENABLE (1u << 30)
#define BLM_PCH_POLARITY (1u << 29)
#define DUTY_MASK 0xffffu
#define MAP_LEN 0x100000u

static char root[256] = "";

static void path(char *out, size_t n, const char *p) { snprintf(out, n, "%s%s", root, p); }

static void say(const char *msg)
{
    char p[300];
    fprintf(stderr, "carrel-curtain: %s\n", msg);
    path(p, sizeof p, "/dev/kmsg");
    int fd = open(p, O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        char line[400];
        int n = snprintf(line, sizeof line, "<6>carrel-curtain: %s\n", msg);
        if (n > 0) (void)!write(fd, line, (size_t)n);
        close(fd);
    }
}

static int read_file(const char *rel, char *buf, size_t n)
{
    char p[300];
    path(p, sizeof p, rel);
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t r = read(fd, buf, n - 1);
    close(fd);
    if (r < 0) return -1;
    buf[r] = 0;
    return 0;
}

static int exists(const char *rel)
{
    char p[300];
    struct stat st;
    path(p, sizeof p, rel);
    return stat(p, &st) == 0;
}

struct regs {
    volatile uint32_t *bar;
    uint32_t cpu_ctl2, cpu_ctl, pch_ctl1, pch_ctl2;
    int cpu_mode;      /* the duty is in BLC_PWM_CPU_CTL */
    uint32_t reg;      /* the register with the duty in it */
    uint32_t duty, max;
};

static uint32_t rd(struct regs *r, uint32_t off) { return r->bar[off / 4]; }
static void wr(struct regs *r, uint32_t off, uint32_t v) { r->bar[off / 4] = v; }

/* Map BAR 0 and read the backlight registers. 0, or -1 with a message. */
static int open_regs(struct regs *r, int writable, char *why, size_t n)
{
    char p[300];
    struct stat st;
    path(p, sizeof p, "/sys/bus/pci/devices/0000:00:02.0/resource0");
    int fd = open(p, (writable ? O_RDWR : O_RDONLY) | O_SYNC | O_CLOEXEC);
    if (fd < 0 || fstat(fd, &st) != 0) {
        snprintf(why, n, "can't open the graphics registers (%s)", strerror(errno));
        if (fd >= 0) close(fd);
        return -1;
    }
    /* sysfs gives a PCI resource the BAR's size; a test's plain file its own. */
    if ((size_t)st.st_size < MAP_LEN) {
        snprintf(why, n, "graphics registers too small (%lld bytes)", (long long)st.st_size);
        close(fd);
        return -1;
    }
    void *m = mmap(NULL, MAP_LEN, PROT_READ | (writable ? PROT_WRITE : 0), MAP_SHARED, fd, 0);
    close(fd);
    if (m == MAP_FAILED) {
        snprintf(why, n, "can't map the graphics registers (%s)", strerror(errno));
        return -1;
    }
    r->bar = m;
    r->cpu_ctl2 = rd(r, BLC_PWM_CPU_CTL2);
    r->cpu_ctl = rd(r, BLC_PWM_CPU_CTL);
    r->pch_ctl1 = rd(r, BLC_PWM_PCH_CTL1);
    r->pch_ctl2 = rd(r, BLC_PWM_PCH_CTL2);
    /* As i915 decides (lpt_setup_backlight): the CPU's register while both PWMs are on and the
     * PCH isn't overriding the CPU's. (Sandy/Ivy Bridge: both on, no override bit: the CPU's.) */
    r->cpu_mode = (r->pch_ctl1 & BLM_PCH_PWM_ENABLE) && (r->cpu_ctl2 & BLM_PWM_ENABLE) &&
                  !(r->pch_ctl1 & BLM_PCH_OVERRIDE_ENABLE);
    r->reg = r->cpu_mode ? BLC_PWM_CPU_CTL : BLC_PWM_PCH_CTL2;
    r->duty = rd(r, r->reg) & DUTY_MASK;
    r->max = r->pch_ctl2 >> 16;   /* the PWM's period: the brightest */
    return 0;
}

static void describe(struct regs *r, char *out, size_t n)
{
    snprintf(out, n, "%s mode, duty %u of %u (CPU_CTL2 %08x CPU_CTL %08x PCH_CTL1 %08x PCH_CTL2 %08x)%s",
             r->cpu_mode ? "CPU" : "PCH", r->duty, r->max, r->cpu_ctl2, r->cpu_ctl, r->pch_ctl1, r->pch_ctl2,
             (r->pch_ctl1 & BLM_PCH_POLARITY) ? ", inverted polarity" : "");
}

/* Why not to touch this machine's backlight, or NULL. */
static const char *not_here(int need_splash)
{
    static char buf[4096];
    if (need_splash) {
        if (read_file("/proc/cmdline", buf, sizeof buf) != 0) return "no kernel command line";
        int splash = 0;
        for (char *t = strtok(buf, " \n"); t; t = strtok(NULL, " \n"))
            if (strcmp(t, "splash") == 0) splash = 1;
        if (!splash) return "not a normal start (no splash): leaving the screen lit";
    }
    if (read_file("/sys/bus/pci/devices/0000:00:02.0/vendor", buf, sizeof buf) != 0 || strtoul(buf, NULL, 16) != 0x8086)
        return "not Intel graphics: nothing to do";
    if (exists("/sys/bus/acpi/devices/APP000B:00"))
        return "a Mac with two graphics chips (gmux): its backlight isn't Intel's, nothing to do";
    return NULL;
}

static int checks(struct regs *r, char *why, size_t n)
{
    if (r->pch_ctl1 & BLM_PCH_POLARITY) {
        snprintf(why, n, "inverted polarity (0 would be brightest): leaving the screen lit");
        return -1;
    }
    /* The PCH's period is the brightest in PCH mode; in CPU mode i915 takes it from elsewhere. */
    if (r->duty == 0 || (!r->cpu_mode && (r->max == 0 || r->duty > r->max))) {
        snprintf(why, n, "the backlight isn't set up as expected: leaving it");
        return -1;
    }
    return 0;
}

static void set_duty(struct regs *r, uint32_t duty)
{
    wr(r, r->reg, (rd(r, r->reg) & ~DUTY_MASK) | (duty & DUTY_MASK));
    (void)rd(r, r->reg);   /* posting read */
}

int main(int argc, char **argv)
{
    const char *env = getenv("CARREL_CURTAIN_ROOT");
    if (env) snprintf(root, sizeof root, "%s", env);
    int show = argc > 1 && strcmp(argv[1], "--show") == 0;
    int blink = argc > 2 && strcmp(argv[1], "--blink") == 0 ? atoi(argv[2]) : 0;
    int restore = argc > 1 && strcmp(argv[1], "--restore") == 0;
    if (argc > 1 && !show && !blink && !restore) {
        fprintf(stderr, "usage: carrel-curtain [--show | --blink SECONDS | --restore]\n");
        return 2;
    }
    char msg[300], what[700];
    struct regs r;
    if (restore) {
        char note[200];
        unsigned duty = 0;
        if (read_file("/run/carrel-curtain", note, sizeof note) != 0) return 0;   /* no curtain this start */
        char *d = strstr(note, "duty=");
        if (d) duty = (unsigned)strtoul(d + 5, NULL, 10);
        if (!duty || not_here(0) || open_regs(&r, 1, msg, sizeof msg) != 0) return 0;
        if (r.duty * 20 >= duty) return 0;   /* lit: Linux faded it in */
        set_duty(&r, duty);
        snprintf(msg, sizeof msg, "the screen was still dark: backlight back to the firmware's %u", duty);
        say(msg);
        return 0;
    }
    const char *skip = not_here(!show && !blink);
    if (skip) {
        say(skip);
        return 0;
    }
    if (open_regs(&r, !show, msg, sizeof msg) != 0) {
        say(msg);
        return show ? 1 : 0;
    }
    describe(&r, what, sizeof what);
    if (show) {
        printf("%s\n", what);
        if (checks(&r, msg, sizeof msg) != 0) printf("would leave it: %s\n", msg);
        else printf("would set the duty in %s (0x%05X) to 0\n", r.cpu_mode ? "BLC_PWM_CPU_CTL" : "BLC_PWM_PCH_CTL2", r.reg);
        return 0;
    }
    if (checks(&r, msg, sizeof msg) != 0) {
        snprintf(what + strlen(what), sizeof what - strlen(what), "; %s", msg);
        say(what);
        return 0;
    }
    uint32_t before = r.duty;
    set_duty(&r, 0);
    uint32_t after = rd(&r, r.reg) & DUTY_MASK;
    if (blink) {
        printf("%s\noff for %d seconds...\n", what, blink);
        fflush(stdout);
        sleep((unsigned)blink);
        set_duty(&r, before);
        printf("back to %u (now %u)\n", before, rd(&r, r.reg) & DUTY_MASK);
        return 0;
    }
    snprintf(msg, sizeof msg, "backlight off for the takeover: %s, duty %u -> %u", r.cpu_mode ? "CPU" : "PCH", before, after);
    say(msg);
    /* For carrel-backlight: what the firmware had, if Linux has no saved brightness. */
    char p[300];
    path(p, sizeof p, "/run/carrel-curtain");
    FILE *f = fopen(p, "w");
    if (f) {
        fprintf(f, "mode=%s\nduty=%u\nmax=%u\n", r.cpu_mode ? "cpu" : "pch", before, r.max);
        fclose(f);
    }
    return 0;
}
