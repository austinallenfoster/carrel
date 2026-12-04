/*
 * carrel-screen: Haint Blue's install screen. Paper, the logo, a step message and a progress bar
 * with the ghost at its tip, drawn straight onto the frame buffer (/dev/fb0) on a console of
 * its own (tty5), over the Debian installer. The installer keeps running on tty1, untouched:
 * when this exits, the console switches back and the installer's screen is there as it was.
 *
 *   carrel-screen run IMGDIR CMDFILE KEYFILE   draw; follow commands appended to CMDFILE;
 *                                              append each key pressed to KEYFILE
 *   carrel-screen restore                      tty5 back to text and the console back to tty1
 *                                              (safe to run any time, even after a crash)
 *   carrel-screen render IMGDIR OUT.ppm W H COMMAND...
 *                                              draw into a picture instead (tests, previews)
 *
 * Commands, one per line:  q  the erase question     c  "nothing was changed"
 *                          s:NAME  a step's message (msg-NAME.png)
 *                          p:N  progress, 0-100 (the bar eases toward it)     quit
 * Pictures: the PNGs in IMGDIR (tools/logo/make-install-theme.py). ghost-0.png to ghost-7.png:
 * the ghost's hem fluttering, a frame about every 130 ms (ghost.png alone: a still ghost). Built statically (with libpng
 * and zlib) by tools/build-iso.sh. MIT licensed, like the rest of Haint Blue.
 */
#include <errno.h>
#include <png.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define OWN_VT 5
#define HOME_VT 1
#define PAPER 0xF6F4EFu

typedef struct { uint32_t w, h; uint8_t *px; } img_t;

static int fb = -1, tty = -1;
static uint8_t *fbmem;
static size_t fblen;
static struct fb_var_screeninfo vi;
static struct fb_fix_screeninfo fi;
static uint32_t *buf;          /* back buffer, 0xRRGGBB */
static int W, H, S = 1;        /* screen size, picture scale */
static struct termios saved_tio;
static int have_tio;
static volatile sig_atomic_t stop;
static const char *imgdir;

/* A line for the log, and for the serial port too where there is one (the test machines read
 * it; a Mac has none). */
static void say(const char *fmt, ...) {
  char line[256];
  va_list ap; va_start(ap, fmt); vsnprintf(line, sizeof line, fmt, ap); va_end(ap);
  char up[32] = "";
  FILE *u = fopen("/proc/uptime", "r");
  if (u) { double t; if (fscanf(u, "%lf", &t) == 1) snprintf(up, sizeof up, "[%.1fs]", t); fclose(u); }
  /* (the time goes last: the install steps look for "carrel-screen: ready") */
  printf("carrel-screen: %s %s\n", line, up); fflush(stdout);
  int f = open("/dev/ttyS0", O_WRONLY | O_NOCTTY | O_NONBLOCK);
  if (f >= 0) { dprintf(f, "carrel-screen: %s %s\r\n", line, up); close(f); }
}

static void die(const char *fmt, ...) {
  va_list ap; va_start(ap, fmt);
  fprintf(stderr, "carrel-screen: "); vfprintf(stderr, fmt, ap); fprintf(stderr, "\n");
  va_end(ap); exit(1);
}

/* The console's text drawing (fbcon) can paint over the screen when the display is reset
 * under it, even while this owns it. While the screen is up, the text console is detached
 * from the display, so nothing else draws there; it's attached again whenever the installer's
 * own screen comes back. A graphics driver taking over the display (on a real Mac, Intel's,
 * loaded while the installer detects the hardware) attaches it again by itself: so this is
 * checked a few times a second, and done again whenever it has. Returns 1 if it changed. */
static int text_console(int on) {
  int changed = 0;
  for (int i = 0; i < 4; i++) {
    char path[64], name[128] = "";
    snprintf(path, sizeof path, "/sys/class/vtconsole/vtcon%d/name", i);
    FILE *f = fopen(path, "r");
    if (!f) continue;
    if (!fgets(name, sizeof name, f)) name[0] = 0;
    fclose(f);
    if (!strstr(name, "frame buffer")) continue;
    snprintf(path, sizeof path, "/sys/class/vtconsole/vtcon%d/bind", i);
    char now[8] = "";
    if ((f = fopen(path, "r"))) { if (!fgets(now, sizeof now, f)) now[0] = 0; fclose(f); }
    if (now[0] == (on ? '1' : '0')) continue;
    if ((f = fopen(path, "w"))) { fputs(on ? "1" : "0", f); fclose(f); changed = 1; }
  }
  return changed;
}

static void restore(void) {
  text_console(1);
  int t = tty >= 0 ? tty : open("/dev/tty" "5", O_RDWR | O_NOCTTY);
  if (t >= 0) {
    ioctl(t, KDSETMODE, KD_TEXT);
    if (have_tio) tcsetattr(t, TCSANOW, &saved_tio);
  }
  int c = open("/dev/tty0", O_RDWR | O_NOCTTY);
  if (c < 0) c = t;
  if (c >= 0) { ioctl(c, VT_ACTIVATE, HOME_VT); ioctl(c, VT_WAITACTIVE, HOME_VT); }
}

static volatile sig_atomic_t got_signal;
static void on_signal(int s) { got_signal = s; stop = 2; }   /* 2: told to stop by a signal */

static img_t load(const char *name) {
  img_t im = {0, 0, NULL};
  char path[512];
  snprintf(path, sizeof path, "%s/%s.png", imgdir, name);
  png_image pi; memset(&pi, 0, sizeof pi); pi.version = PNG_IMAGE_VERSION;
  if (!png_image_begin_read_from_file(&pi, path)) return im;
  pi.format = PNG_FORMAT_RGBA;
  if (pi.width < 8192 && pi.height < 8192 && (im.px = malloc(PNG_IMAGE_SIZE(pi))) &&
      png_image_finish_read(&pi, NULL, im.px, 0, NULL)) {
    im.w = pi.width; im.h = pi.height;
  } else {
    free(im.px); im.px = NULL; png_image_free(&pi);
  }
  return im;
}

static void fill(int x, int y, int w, int h, uint32_t c) {
  for (int j = y < 0 ? 0 : y; j < y + h && j < H; j++)
    for (int i = x < 0 ? 0 : x; i < x + w && i < W; i++) buf[j * W + i] = c;
}

/* Draw a picture with its top-left at x,y, scaled by S, optionally stretched to width sw. */
static void blit(const img_t *im, int x, int y, int sw) {
  if (!im->px) return;
  int dw = sw > 0 ? sw : (int)im->w * S, dh = (int)im->h * S;
  for (int j = 0; j < dh; j++) {
    int yy = y + j; if (yy < 0 || yy >= H) continue;
    const uint8_t *row = im->px + (size_t)(j / S) * im->w * 4;
    for (int i = 0; i < dw; i++) {
      int xx = x + i; if (xx < 0 || xx >= W) continue;
      const uint8_t *p = row + (size_t)(sw > 0 ? (uint64_t)i * im->w / dw : (unsigned)(i / S)) * 4;
      unsigned a = p[3];
      if (!a) continue;
      uint32_t d = buf[yy * W + xx];
      unsigned r = (p[0] * a + ((d >> 16) & 255) * (255 - a)) / 255;
      unsigned g = (p[1] * a + ((d >> 8) & 255) * (255 - a)) / 255;
      unsigned b = (p[2] * a + (d & 255) * (255 - a)) / 255;
      buf[yy * W + xx] = r << 16 | g << 8 | b;
    }
  }
}

static inline uint32_t chan(unsigned v, const struct fb_bitfield *f) {
  return f->length ? (uint32_t)(v >> (8 - f->length)) << f->offset : 0;
}

static void flush(int y0, int y1) {
  if (!fbmem) return;
  if (y0 < 0) y0 = 0;
  if (y1 > H) y1 = H;
  int bpp = vi.bits_per_pixel / 8;
  for (int y = y0; y < y1; y++) {
    uint8_t *dst = fbmem + (size_t)(y + vi.yoffset) * fi.line_length + (size_t)vi.xoffset * bpp;
    for (int x = 0; x < W; x++) {
      uint32_t c = buf[y * W + x];
      uint32_t v = chan(c >> 16 & 255, &vi.red) | chan(c >> 8 & 255, &vi.green) | chan(c & 255, &vi.blue);
      if (bpp == 4) ((uint32_t *)dst)[x] = v;
      else if (bpp == 2) ((uint16_t *)dst)[x] = (uint16_t)v;
      else if (bpp == 3) { dst[x * 3] = v; dst[x * 3 + 1] = v >> 8; dst[x * 3 + 2] = v >> 16; }
    }
  }
  msync(fbmem, fblen, MS_ASYNC);
}

/* --- the screen ------------------------------------------------------------------------ */
static img_t logo, track, fillimg, ghost, footer, msg, big;
#define GHOST_FRAMES 8
static img_t ghosts[GHOST_FRAMES];
static int nghosts, gframe;

/* The ghost's frames (ghost-N.png), else the one picture; ghost is the first, for sizes. */
static void load_ghosts(void) {
  nghosts = 0;
  for (int i = 0; i < GHOST_FRAMES; i++) {
    char n[16]; snprintf(n, sizeof n, "ghost-%d", i);
    img_t g = load(n);
    if (!g.px) break;
    ghosts[nghosts++] = g;
  }
  if (!nghosts) { ghosts[0] = load("ghost"); nghosts = ghosts[0].px ? 1 : 0; }
  ghost = ghosts[0];
}
static char mode = 'p';                 /* p: progress, q/c: a big message */
static int final_screen;                /* "done" is up: the screen stays through the restart */
static char cur_msg[64];
static double shown = 0, target = 0;
static int bx, by, bw, bh;

static void set_msg(const char *name) {
  char n[80]; snprintf(n, sizeof n, "msg-%s", name);
  img_t m = load(n);
  if (!m.px) return;
  free(msg.px); msg = m;
}

static void draw_bar(void) {
  int top = by + bh - (int)ghost.h * S - 2, bottom = by + bh + 2;
  fill(0, top, W, bottom - top, PAPER);
  blit(&track, bx, by, 0);
  int fw = (int)(bw * shown); if (fw < 2 * S) fw = 2 * S;
  blit(&fillimg, bx, by, fw);
  /* the ghost rides the tip, its hem trailing back along the filled part */
  const img_t *g = nghosts ? &ghosts[gframe % nghosts] : &ghost;
  blit(g, bx + fw - 2 * S, by + bh - (int)g->h * S, 0);
  flush(top, bottom);
}

static void draw_all(void) {
  fill(0, 0, W, H, PAPER);
  blit(&logo, (W - (int)logo.w * S) / 2, (int)(H * 0.28) - (int)logo.h * S / 2, 0);
  if (mode == 'p') {
    blit(&msg, (W - (int)msg.w * S) / 2, by + bh - ((int)ghost.h + 18 + (int)msg.h) * S, 0);
    blit(&footer, (W - (int)footer.w * S) / 2, (int)(H * 0.86), 0);
    flush(0, H);
    draw_bar();
  } else {
    blit(&big, (W - (int)big.w * S) / 2, (int)(H * 0.50), 0);
    flush(0, H);
  }
}

static void command(char *line) {
  if (!strcmp(line, "quit")) { stop = 1; return; }
  if (!strcmp(line, "q") || !strcmp(line, "c")) {
    free(big.px); big = load(line[0] == 'q' ? "msg-question" : "msg-cancelled");
    mode = line[0]; draw_all(); return;
  }
  if (!strncmp(line, "s:", 2)) {
    if (!strcmp(line + 2, "done")) final_screen = 1;
    if (mode == 'p' && !strcmp(cur_msg, line + 2)) return;   /* already showing it */
    snprintf(cur_msg, sizeof cur_msg, "%s", line + 2);
    set_msg(line + 2); mode = 'p'; draw_all(); return;
  }
  if (!strncmp(line, "p:", 2)) {
    int p = atoi(line + 2);
    if (p < 0) p = 0;
    if (p > 100) p = 100;
    if (p / 100.0 > target) target = p / 100.0;
  }
}

/* Open and map the frame buffer, and lay the screen out for its size. 0 on success. */
static struct stat fbstat;
static int fb_open(int quiet) {
  int f = open("/dev/fb0", O_RDWR);
  if (f < 0) { if (!quiet) fprintf(stderr, "carrel-screen: no /dev/fb0: %s\n", strerror(errno)); return -1; }
  struct fb_var_screeninfo v; struct fb_fix_screeninfo x;
  if (ioctl(f, FBIOGET_VSCREENINFO, &v) || ioctl(f, FBIOGET_FSCREENINFO, &x) ||
      (v.bits_per_pixel != 32 && v.bits_per_pixel != 24 && v.bits_per_pixel != 16)) {
    if (!quiet) fprintf(stderr, "carrel-screen: unusable frame buffer (%u bits per pixel)\n", v.bits_per_pixel);
    close(f); return -1;
  }
  size_t len = (size_t)x.line_length * (v.yres + v.yoffset);
  if (len > x.smem_len && x.smem_len) len = x.smem_len;
  uint8_t *m = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0);
  if (m == MAP_FAILED) { close(f); return -1; }
  uint32_t *b = realloc(buf, (size_t)v.xres * v.yres * 4);
  if (!b) { munmap(m, len); close(f); return -1; }
  if (fbmem) munmap(fbmem, fblen);
  if (fb >= 0) close(fb);
  fb = f; fbmem = m; fblen = len; vi = v; fi = x; buf = b;
  fstat(fb, &fbstat);
  W = vi.xres; H = vi.yres;
  S = W >= 2300 ? 2 : 1;
  bw = (int)track.w * S; bh = (int)track.h * S;
  bx = (W - bw) / 2; by = (int)(H * 0.62);
  return 0;
}

/* The installer can swap the firmware's frame buffer for a graphics driver's while this
 * runs: then /dev/fb0 is a new device, and the screen is drawn again on it. */
static void fb_check(void) {
  struct stat st;
  if (stat("/dev/fb0", &st) != 0) return;
  int changed = st.st_rdev != fbstat.st_rdev || st.st_ino != fbstat.st_ino;
  if (!changed) {
    /* The same device name can come back as a different driver's screen (the firmware's,
     * then the graphics driver's): compare what it is, not just its name. */
    int f = open("/dev/fb0", O_RDONLY);
    struct fb_fix_screeninfo x;
    if (f >= 0 && ioctl(f, FBIOGET_FSCREENINFO, &x) == 0)
      changed = strncmp(x.id, fi.id, sizeof x.id) != 0 || x.smem_start != fi.smem_start;
    if (f >= 0) close(f);
  }
  if (changed && fb_open(1) == 0) {
    say("new frame buffer %dx%d (%.16s)", W, H, fi.id);
    text_console(0);
    ioctl(tty, KDSETMODE, KD_GRAPHICS);
    draw_all();
  }
}

/* The installer switches the screen back to its own console now and then (while it loads
 * its parts, or when a graphics driver takes over): take it right back and draw again, so
 * its blue screen never shows. Only while this runs; when Haint Blue steps aside for one of
 * the installer's own questions, this has already quit. */
/* Something else drew over the screen (the console's text, redrawn when the display is
 * reset under it): look at a few spots along the edges, which are always plain paper here,
 * and if they aren't, draw everything again. */
static int overdrawn_logged;
static void keep_picture(void) {
  if (!fbmem) return;
  int bpp = vi.bits_per_pixel / 8;
  if (bpp != 4 && bpp != 2) return;
  int pts[8][2] = { {4, 4}, {W - 5, 4}, {4, H - 5}, {W - 5, H - 5}, {W / 2, 4}, {W / 2, H - 5}, {4, H / 2}, {W - 5, H / 2} };
  int off = 0;
  for (int i = 0; i < 8; i++) {
    int x = pts[i][0], y = pts[i][1];
    uint32_t c = buf[y * W + x];
    uint32_t want = chan(c >> 16 & 255, &vi.red) | chan(c >> 8 & 255, &vi.green) | chan(c & 255, &vi.blue);
    uint8_t *row = fbmem + (size_t)(y + vi.yoffset) * fi.line_length + (size_t)vi.xoffset * bpp;
    uint32_t have = bpp == 4 ? ((uint32_t *)row)[x] : ((uint16_t *)row)[x];
    if (bpp == 4) { have &= 0xFFFFFF; want &= 0xFFFFFF; }
    if (have != want) off++;
  }
  if (off >= 2) {
    draw_all();
    if (overdrawn_logged < 5) { overdrawn_logged++; say("drew again: something else had drawn over the screen"); }
  }
}

static void keep_vt(void) {
  struct vt_stat vs;
  if (text_console(0)) {
    draw_all();
    say("text console attached itself to the screen again: detached, and drew again");
  }
  if (ioctl(tty, VT_GETSTATE, &vs) == 0 && vs.v_active != OWN_VT) {
    if (ioctl(tty, VT_ACTIVATE, OWN_VT) == 0 && ioctl(tty, VT_WAITACTIVE, OWN_VT) == 0) {
      ioctl(tty, KDSETMODE, KD_GRAPHICS);
      draw_all();
      say("took the screen back from tty%u", vs.v_active);
    }
    return;
  }
  /* The installer's own screen writes to whichever console is in front (/dev/tty0), which
   * is this one, and setting up its keyboard or font there can switch it back to text. */
  int m = KD_GRAPHICS;
  if (ioctl(tty, KDGETMODE, &m) == 0 && m != KD_GRAPHICS) {
    ioctl(tty, KDSETMODE, KD_GRAPHICS);
    draw_all();
    say("back to graphics after a switch to text");
  }
}

static int run(const char *cmdfile, const char *keyfile) {
  logo = load("logo"); track = load("track"); fillimg = load("fill"); load_ghosts();
  footer = load("msg-footer"); set_msg("start");
  if (!logo.px || !track.px || !fillimg.px || !ghost.px) die("pictures missing in %s", imgdir);
  if (fb_open(0) != 0) exit(1);

  if ((tty = open("/dev/tty" "5", O_RDWR | O_NOCTTY)) < 0) die("no tty5: %s", strerror(errno));
  struct sigaction sa; memset(&sa, 0, sizeof sa); sa.sa_handler = on_signal;
  sigaction(SIGTERM, &sa, NULL); sigaction(SIGINT, &sa, NULL);
  /* A hang-up only means a session it was started from ended (the installer's start-up, or
   * one of its steps): not a reason to leave the screen. */
  signal(SIGHUP, SIG_IGN);
  if (tcgetattr(tty, &saved_tio) == 0) {
    have_tio = 1;
    struct termios t = saved_tio;
    t.c_lflag &= ~(ICANON | ECHO | ISIG); t.c_iflag &= ~(ICRNL | IXON);
    t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
    tcsetattr(tty, TCSANOW, &t);
  }
  if (ioctl(tty, VT_ACTIVATE, OWN_VT) || ioctl(tty, VT_WAITACTIVE, OWN_VT)) { restore(); die("can't switch to tty5: %s", strerror(errno)); }
  ioctl(tty, KDSETMODE, KD_GRAPHICS);
  tcflush(tty, TCIFLUSH);
  text_console(0);
  draw_all();
  say("ready %dx%d, %u bits per pixel, scale %d, %.16s", W, H, vi.bits_per_pixel, S, fi.id);
  fflush(stdout);

  off_t done = 0;
  unsigned ticks = 0;
  char line[256]; size_t ll = 0;
  int kf = open(keyfile, O_WRONLY | O_CREAT | O_APPEND, 0644);
  for (;;) {
    if (stop == 1) break;
    /* Until the install is done, a stray "everyone stop" from the installer is noted and
     * passed over: Haint Blue's own steps take the screen down with "quit" (or kill -9). */
    if (stop == 2) {
      if (final_screen) break;
      say("passed over signal %d", (int)got_signal); stop = 0; got_signal = 0;
    }
    struct pollfd pf = { tty, POLLIN, 0 };
    poll(&pf, 1, 33);
    if (pf.revents & POLLIN) {
      char k[16]; ssize_t n = read(tty, k, sizeof k);
      for (ssize_t i = 0; i < n; i++)
        if (kf >= 0 && ((k[i] >= 'a' && k[i] <= 'z') || (k[i] >= 'A' && k[i] <= 'Z'))) {
          char out[2] = { k[i], '\n' }; if (write(kf, out, 2) < 0) {}
        }
    }
    struct stat st;
    if (stat(cmdfile, &st) == 0 && st.st_size > done) {
      int cf = open(cmdfile, O_RDONLY);
      if (cf >= 0) {
        lseek(cf, done, SEEK_SET);
        char b[1024]; ssize_t n;
        while ((n = read(cf, b, sizeof b)) > 0) {
          done += n;
          for (ssize_t i = 0; i < n; i++) {
            if (b[i] == '\n') { line[ll] = 0; command(line); ll = 0; }
            else if (ll < sizeof line - 1) line[ll++] = b[i];
          }
        }
        close(cf);
      }
    }
    if (++ticks % 10 == 0) fb_check();   /* three times a second */
    if (ticks % 6 == 0) { keep_vt(); keep_picture(); }   /* five times a second */
    int redraw = 0;
    if (mode == 'p' && shown < target) {
      shown += (target - shown) * 0.06 + 0.0005;
      if (shown > target) shown = target;
      redraw = 1;
    }
    /* the hem flutters: the next frame about every 130 ms */
    if (mode == 'p' && nghosts > 1 && ticks % 4 == 0) { gframe = (gframe + 1) % nghosts; redraw = 1; }
    if (redraw) draw_bar();
  }
  /* Once the install is done, the installer ends everything with a signal before the
   * restart: leave the screen as it is (still in graphics mode, so nothing the system prints
   * on its way down shows), and the Mac restarts from Haint Blue's finished screen. */
  if (final_screen && stop == 2) { say("left up for the restart"); return 0; }
  restore();
  if (stop == 2) say("stopped by signal %d", (int)got_signal); else say("done");
  return 0;
}

static int render(const char *out, int w, int h, char **cmds, int n) {
  W = w; H = h; S = W >= 2300 ? 2 : 1;
  if (!(buf = malloc((size_t)W * H * 4))) die("out of memory");
  logo = load("logo"); track = load("track"); fillimg = load("fill"); load_ghosts();
  footer = load("msg-footer"); set_msg("start");
  if (!logo.px || !track.px || !fillimg.px || !ghost.px) die("pictures missing in %s", imgdir);
  bw = (int)track.w * S; bh = (int)track.h * S;
  bx = (W - bw) / 2; by = (int)(H * 0.62);
  draw_all();
  for (int i = 0; i < n; i++) { command(cmds[i]); shown = target; if (mode == 'p') draw_bar(); }
  FILE *f = fopen(out, "wb");
  if (!f) die("can't write %s", out);
  fprintf(f, "P6\n%d %d\n255\n", W, H);
  for (int i = 0; i < W * H; i++) { fputc(buf[i] >> 16 & 255, f); fputc(buf[i] >> 8 & 255, f); fputc(buf[i] & 255, f); }
  fclose(f);
  return 0;
}

int main(int argc, char **argv) {
  if (argc >= 6 && !strcmp(argv[1], "render")) { imgdir = argv[2]; return render(argv[3], atoi(argv[4]), atoi(argv[5]), argv + 6, argc - 6); }
  if (argc == 2 && !strcmp(argv[1], "restore")) { restore(); return 0; }
  if (argc == 5 && !strcmp(argv[1], "run")) { imgdir = argv[2]; return run(argv[3], argv[4]); }
  fprintf(stderr, "usage: carrel-screen run IMGDIR CMDFILE KEYFILE | restore | render IMGDIR OUT.ppm W H COMMAND...\n");
  return 2;
}
