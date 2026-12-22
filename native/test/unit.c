// Springs, painting, parsing and gestures, without Wayland.
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
static int moving_said, shakes, rushes;
static int heard(const char *s) { moving_said += !strcmp(s, "moving"); shakes += !strcmp(s, "shake"); rushes += !strcmp(s, "rush"); return 0; }
#define puts heard
#define OMIWINK_TEST
#include "../omiwink-face.c"

static int failed;
#define CHECK(ok, ...) do { if (!(ok)) { failed++; printf("FAIL %s:%d ", __func__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)
static double rnd(double lo, double hi) { return lo + (hi - lo) * rand() / RAND_MAX; }
static const char *NAME[ALL] = { "gx", "gy", "tilt", "sx", "sy", "expr", "pulse", "wink", "smile", "lids", "spark", "bubbles",
                                 "blush", "heart", "zzz", "note", "bang", "mouth", "blink" };
static double raw(int i) { return ch[i].to + ch[i].off; }

static void springs(void) {
  double t = clock_ms = 1000;
  // Settles exactly, in one leap as in many steps, and gets there in time.
  for (int i = 0; i < CHANNELS; i++) {
    snap();
    aim(i, KIND[i].hi);
    double from = fabs(ch[i].off), big, small;
    advance(t += 250);
    big = raw(i);
    if (i != BLUSH) CHECK(fabs(ch[i].off) < .13 * from, "%s has %.2f of its way left after 250 ms", NAME[i], ch[i].off / from);
    snap(); ch[i].to = 0; aim(i, KIND[i].hi);
    for (int k = 0; k < 250; k++) advance(t += 1);
    small = raw(i);
    CHECK(fabs(big - small) < .1 / KIND[i].reach, "%s: one step %.4f, many %.4f", NAME[i], big, small);
    advance(t += 3000);
    CHECK(!animating() && value(i) == KIND[i].hi, "%s did not settle", NAME[i]);
    ch[i].to = 0;
  }
  // Random retargets: position and velocity carry over, and where overshoot
  // is forbidden a target is never passed.
  px_per_unit = 100;  // settle finely, so that snapping does not hide a jump
  for (int i = 0; i < CHANNELS; i++) for (int k = 0; k < 4000; k++) {
    double x = raw(i), v = ch[i].vel;
    aim(i, rnd(KIND[i].lo, KIND[i].hi));
    CHECK(fabs(raw(i) - x) < 1e-9 && ch[i].vel == v, "%s jumped", NAME[i]);
    double side = ch[i].off;
    for (int n = rand() % 40; n > 0; n--) {
      advance(t += rnd(.5, 20));
      if (KIND[i].zeta >= 1) CHECK(ch[i].off * side >= -1e-6, "%s passed its target by %g", NAME[i], ch[i].off);
      CHECK(value(i) >= KIND[i].lo && value(i) <= KIND[i].hi, "%s out of range", NAME[i]);
      CHECK(isfinite(ch[i].off) && isfinite(ch[i].vel), "%s not finite", NAME[i]);
      if (!ch[i].run) break;
    }
  }
  px_per_unit = 1;
  // A blink on top of a blink goes on from where the lids are.
  snap();
  start_blink(1);
  advance(t += 60);
  double was = value(BLINK);
  start_blink(3);
  CHECK(value(BLINK) == was && was > .5, "blink restarted from %.2f", was);
  int shut = 0;
  for (double before = 0; animating() && shut < 9; before = value(BLINK)) { advance(t += 5); shut += before < .9 && value(BLINK) >= .9; }
  CHECK(shut == 3 && value(BLINK) == 0, "%d blinks, ended at %.2f", shut, value(BLINK));
  snap();
  for (int i = 0; i < ALL; i++) ch[i].to = 0;
}

enum { MOST = 120 };
static uint32_t a[MOST * MOST], b[MOST * MOST];

// What the first version drew for an empty pose.
static uint32_t plain_face(double x, double y, double scale) {
  Color o = { 0, 0, 0, 0 };
  double cover = clamp01(.5 - (length(x, y) - 9) * scale);
  over(&o, face_color, cover);
  for (int e = -1; e < 2 && cover > 0; e += 2)
    over(&o, eye_color, clamp01(.5 - rounded_box(x - e * 3.15, y, 3.06, 6.48, 1.53) * scale));
  return pack(o);
}
static int differ(uint32_t p, uint32_t q) {
  int most = 0;
  for (int s = 0; s < 32; s += 8) most = fmax(most, abs((int)(p >> s & 255) - (int)(q >> s & 255)));
  return most;
}

static void painting(void) {
  static const double SCALES[] = { 1, 4 / 3.0, 1.5, 2 };
  int worst = 0;
  for (int k = 0; k < 4; k++) {
    int n = (int)(28 * SCALES[k] + .5);
    paint(a, n, n / 28.0, 14, 14);
    for (int i = 0; i < n * n; i++) worst = fmax(worst, differ(a[i], plain_face((i % n + .5) / (n / 28.0) - 14, (i / n + .5) / (n / 28.0) - 14, n / 28.0)));
  }
  CHECK(worst <= 1, "an empty pose is off by %d", worst);

  // Any pose, on a canvas with room to spare: nothing outside the surface,
  // and the shortcuts leave nothing out.
  for (int k = 0; k < 6000; k++) {
    double size = 14 + rand() % 11, unit = size / 18, scale = SCALES[rand() % 4];
    int wide = 2 * (int)ceil(size * 14 / 18 - 1e-6), n = (int)(wide * scale + .5), pad = 8, m = n + 2 * pad;
    double s = (double)n / wide * unit, c = wide / 2 / unit;
    if (m > MOST) continue;
    for (int i = 0; i < ALL; i++) ch[i].to = rand() % 3 ? 0 : rand() % 2 ? rnd(KIND[i].lo, KIND[i].hi) : rand() % 2 ? KIND[i].hi : KIND[i].lo;
    draw_everywhere = true;
    paint(a, m, s, c + pad / s, c + pad / s);
    draw_everywhere = false;
    paint(b, m, s, c + pad / s, c + pad / s);
    int out = 0, missed = 0;
    for (int i = 0; i < m * m; i++) {
      int x = i % m - pad, y = i / m - pad;
      if (a[i] && (x < 0 || y < 0 || x >= n || y >= n)) out++;
      missed = fmax(missed, differ(a[i], b[i]));
    }
    if (out || missed > 1) {
      CHECK(!out, "%d pixels outside the surface, size %g scale %.2f", out, size, scale);
      CHECK(missed <= 1, "the shortcuts miss %d levels, size %g scale %.2f", missed, size, scale);
      for (int i = 0; i < ALL; i++) if (ch[i].to != 0) printf(" %s=%.2f", NAME[i], ch[i].to);
      printf("\n");
      if (failed > 5) break;
    }
  }
  for (int i = 0; i < ALL; i++) ch[i].to = 0;
}

// Everything a command may change.
typedef struct { double to[ALL], place[5], until; Color c[4]; char out[64]; bool flags[6]; int loops; } State;
static State state(void) {
  State s;
  memset(&s, 0, sizeof s);
  for (int i = 0; i < ALL; i++) s.to[i] = ch[i].to;
  s.place[0] = want_x; s.place[1] = want_y; s.place[2] = output_x; s.place[3] = output_y; s.place[4] = want_size;
  s.c[0] = face_color; s.c[1] = eye_color; s.c[2] = accent_color; s.c[3] = heart_color;
  strcpy(s.out, want_output);
  bool f[] = { want_shown, tracking, paused, bored, free_gaze, place_changed };
  memcpy(s.flags, f, sizeof f);
  s.loops = blink_loops; s.until = blink_at;
  return s;
}
static void feed(const char *s, size_t n) {
  while (n) {
    size_t part = sizeof in - in_len;
    if (part > n) part = n;
    if (part > 1 && rand() % 4 == 0) part = 1 + rand() % part;
    memcpy(in + in_len, s, part);
    in_len += part; s += part; n -= part;
    run_lines(clock_ms + 1);
  }
}
#define SAY(s) feed(s "\n", sizeof s)

static void parsing(void) {
  SAY("size 21"); SAY("place eDP-1 10.5 15 -1440 270"); SAY("color #102030 #40506070 #ffffff #FF0000"); SAY("track 1"); SAY("resume");
  SAY("pose .5 -.5 1 2 -2 .1 .2 .3 .4 .5 .6 .7 .1 .2 .3 .4 .5 .6 2");
  CHECK(want_size == 21 && want_x == 10.5 && output_x == -1440 && !strcmp(want_output, "eDP-1") && want_shown, "place or size");
  CHECK(tracking && !paused && ch[GX].to == .5 && ch[MOUTH].to == .6 && ch[BLUSH].to == .1 && !free_gaze, "pose or track");
  CHECK(heart_color.r == 1 && heart_color.g == 0 && fabs(eye_color.a - 64 / 255.0) < 1e-9, "color");
  static const char *BAD[] = { "", " ", "pose", "pose 1 2 3", "pose 0 0 0 0 0 0 0 0 0 0 0 0", "pose 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0",
    "pose 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 x", "pose 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1", "pose nan 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0",
    "pose 0 0 0 0 0 0 0 0 0 nan 0 0 0 0 0 0 0 0", "pose 0 0 0 inf 0 0 0 0 0 0 0 0 0 0 0 0 0 0", "pose 0 0 1e999 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0",
    "pose 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 0", "pose 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 -2", "pose 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 nan",
    "pose 1,0 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1", "place", "place eDP-1", "place eDP-1 1 2 3", "place eDP-1 1 2 3 x", "place eDP-1 1 2 3 4 5",
    "place eDP-1 nan 2 3 4", "place eDP-1 1e300 2 3 4", "place 1 2 3 4", "place aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 2 3 4",
    "size", "size x", "size nan", "size 18 1", "size 18px", "color", "color #111111 #222222", "color #111111 #222222 #333333", "color #111111 #222222 #333333 #44444",
    "color #111111 #222222 #333333 #44444g", "color #111111 #222222 #333333 #444444 #555555", "color 111111 222222 333333 444444", "color #-11111 #222222 #333333 #444444",
    "color #+11111 #222222 #333333 #444444", "blink", "blink x", "blink 1 2", "blink nan", "track", "track 2", "track x", "track 0 0", "track -1", "track 0.5",
    "hide 1", "hidex", "HIDE", "pause now", "resume 1", "bored x", "posepose", "\x01\x02\xff" };
  for (size_t i = 0; i < sizeof BAD / sizeof *BAD; i++) {
    State before = state(), after;
    feed(BAD[i], strlen(BAD[i])); feed("\n", 1);
    after = state();
    CHECK(!memcmp(&before, &after, sizeof after), "\"%s\" changed something", BAD[i]);
  }
  State before = state(), after;
  feed("hide\0\n", 6); feed("x\0hide\n", 7);
  static char big[20000];
  memset(big, 'x', sizeof big);
  for (int k = 4000; k < 4200; k++) { feed(big, k); feed("hide\n", 5); }
  after = state();
  CHECK(!memcmp(&before, &after, sizeof after), "zero bytes or the tail of a long line did something");
  SAY("hide");
  CHECK(!want_shown, "a line after a long one is lost");
  SAY("pose nan nan 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\r");
  CHECK(free_gaze, "nan gaze");
  SAY("size 99"); CHECK(want_size == 24, "size is not capped");
  SAY("blink 1e30"); CHECK(blink_loops == 5, "blinks are not capped");

  // Noise, and valid lines cut up and stirred.
  static const char *GOOD[] = { "size 16\n", "place HDMI-A-1 1 2 3 4\n", "hide\n", "color #000000 #111111 #222222 #333333\n", "pose 1 1 9 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 5\n",
    "pose nan nan 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n", "blink 2\n", "track 1\n", "track 0\n", "bored\n", "pause\n", "resume\n" };
  for (int k = 0; k < 60000; k++) {
    char line[200];
    size_t n;
    if (rand() % 3 == 0) for (n = 0; n < 60; n++) line[n] = rand();
    else {
      const char *g = GOOD[rand() % 12];
      n = strlen(g);
      memcpy(line, g, n);
      for (int c = rand() % 4; c > 0; c--) line[rand() % n] = rand() % 2 ? rand() : "0123456789-. en\n"[rand() % 16];
      if (rand() % 8 == 0) n = rand() % n;
    }
    feed(line, n);
    if (k % 7 == 0) advance(clock_ms + rnd(0, 60));
    if (k % 50 == 0) paint(a, 28, 1, 14, 14);
  }
  for (int i = 0; i < ALL; i++) CHECK(isfinite(value(i)) && value(i) >= KIND[i].lo && value(i) <= KIND[i].hi, "%s ended at %g", NAME[i], value(i));
  CHECK(want_size >= 14 && want_size <= 24 && fabs(want_x) < 1e5, "place or size out of range");
  feed("\n", 1);
}

// ------------------------------------------------------- made-up pointers
enum { FX = 1000, FY = 15 };
typedef void Path(double t, double *x, double *y);
static double par[4];
static void path_shake(double t, double *x, double *y) { *x = 600 + par[0] * sin(2 * M_PI * par[1] * t / 1e3 + par[2]); *y = 500 + .2 * par[0] * sin(4 * M_PI * par[1] * t / 1e3); }
static void path_circle(double t, double *x, double *y) { *x = 600 + par[0] * sin(2 * M_PI * par[1] * t / 1e3); *y = 500 + par[0] * cos(2 * M_PI * par[1] * t / 1e3); }
static double smooth(double s) { s = clamp01(s); return s * s * s * (10 + s * (6 * s - 15)); }  // how a hand moves
static double rush_low;
static void path_rush(double t, double *x, double *y) { double s = smooth((t - 300) / par[0]); *x = par[1] + (FX + par[3] - par[1]) * s; *y = par[2] + (FY + rush_low - par[2]) * s; }
static void path_pass(double t, double *x, double *y) { double s = smooth((t - 300) / par[0]); *x = FX - 900 + 1800 * s; *y = FY + 30; }
static struct { double t, len, x, y; } leg[400];
static void path_life(double t, double *x, double *y) {
  int i = 0;
  while (i < 398 && leg[i + 1].t <= t) i++;
  double s = smooth((t - leg[i].t) / leg[i].len);
  *x = round(leg[i].x + (leg[i + 1].x - leg[i].x) * s); *y = round(leg[i].y + (leg[i + 1].y - leg[i].y) * s);
}
// Follows a path as the helper would, with its own idea of when to look.
static void follow(Path *path, double ms) {
  static double base = 1e6;
  double x, y;
  shakes = rushes = moving_said = 0;
  base += 20000; have_last = false; moving = false; hand.shake_after = hand.rush_after = 0; forget_hand();
  want_x = FX; want_y = FY; output_x = output_y = 0; tracking = true;
  for (double t = rnd(0, 40); t < ms; ) {
    path(t, &x, &y);
    cursor_asked = base + t;
    advance(cursor_asked);
    heard_cursor(cursor_asked, x, y);
    // As the loop does: on the screen's grid.
    t += fmax(refresh_ms, ceil((next_poll - cursor_asked) / refresh_ms - .3) * refresh_ms);
  }
  base += ms;
}
static void gestures(void) {
  int seen = 0, tries = 300;
  for (int k = 0; k < tries; k++) { par[0] = rnd(60, 350); par[1] = rnd(3.2, 6.5); par[2] = rnd(0, 6); follow(path_shake, 2500); seen += shakes == 1; }
  CHECK(seen >= tries * .98, "noticed %d of %d shakes, once each", seen, tries);
  int first = seen;
  par[0] = 150; par[1] = 5; follow(path_shake, 9000);
  CHECK(shakes == 2 || shakes == 3, "9 s of shaking said shake %d times", shakes);
  for (int k = seen = 0; k < tries; k++) { par[0] = rnd(60, 250); par[1] = rnd(.5, 5); follow(path_circle, 3000); seen += shakes; }
  CHECK(!seen, "%d circles were called shakes", seen);
  for (int k = seen = 0; k < tries; k++) { par[0] = rnd(60, 400); par[1] = rnd(.3, 2); par[2] = 0; follow(path_shake, 4000); seen += shakes; }
  CHECK(!seen, "%d calm swings were called shakes", seen);

  for (int k = seen = 0; k < tries; k++) {
    double side = rand() % 2 ? 1 : -1;
    // Flung at the face, and stopping on it.
    par[0] = rnd(130, 210); par[1] = FX + side * rnd(600, 950); par[2] = rnd(300, 900); par[3] = rnd(-12, 12); rush_low = rnd(-8, 8);
    follow(path_rush, 1500); seen += rushes == 1;
  }
  CHECK(seen >= tries * .9, "noticed %d of %d rushes", seen, tries);
  int second = seen;
  for (int k = seen = 0; k < tries; k++) { par[0] = rnd(800, 1500); par[1] = rnd(100, 1800); par[2] = rnd(300, 900); par[3] = 0; follow(path_rush, 2500); seen += rushes; }
  CHECK(!seen, "%d calm visits were called rushes", seen);
  for (int k = seen = 0; k < tries; k++) { par[0] = rnd(250, 900); follow(path_pass, 1500); seen += rushes; }
  CHECK(!seen, "%d passes were called rushes", seen);
  // Aiming at what is around it: the clock, a widget, a browser tab below.
  for (int k = seen = 0; k < 4 * tries; k++) {
    par[1] = rnd(-1300, 1800); par[2] = rnd(100, 1000); par[3] = rnd(-70, 70); rush_low = rnd(-8, 60);
    if (fabs(par[3]) < 24 && rush_low < 16) par[3] = par[3] < 0 ? -40 : 40;  // not the face itself
    par[0] = (180 + 130 * log2(1 + hypot(FX - par[1], par[2]) / 40)) * rnd(.55, 1.2);
    follow(path_rush, 1800); seen += rushes;
  }
  printf("  quick moves to its neighbours called rushes: %d of %d\n", seen, 4 * tries);
  CHECK(seen <= 4 * tries * .03, "%d of %d moves to its neighbours were called rushes", seen, 4 * tries);
  // Ordinary work: a move every now and then, longer ones faster.
  double hours = 0;
  for (int k = seen = 0; k < 60; k++) {
    leg[0].t = 0; leg[0].x = 500; leg[0].y = 500;
    for (int i = 0; i < 399; i++) {
      leg[i + 1].x = rand() % 4 ? clamp(leg[i].x + rnd(-250, 250), 0, 1900) : rnd(0, 1900);
      leg[i + 1].y = rand() % 4 ? clamp(leg[i].y + rnd(-150, 150), 0, 1060) : rand() % 6 ? rnd(0, 1060) : 12;
      leg[i].len = 180 + 130 * log2(1 + hypot(leg[i + 1].x - leg[i].x, leg[i + 1].y - leg[i].y) / 40) * rnd(.8, 1.3);
      leg[i + 1].t = leg[i].t + leg[i].len + rnd(0, 700);
    }
    follow(path_life, leg[398].t); seen += shakes + rushes; hours += leg[398].t / 3.6e6;
    if (shakes + rushes) printf("  note: run %d: %d shakes %d rushes\n", k, shakes, rushes);
  }
  CHECK(seen <= hours, "%d reactions in %.1f hours of ordinary movement", seen, hours);
  printf("  shakes noticed %d/%d, rushes %d/%d, false ones in %.1f h of ordinary movement: %d\n", first, tries, second, tries, hours, seen);

  tracking = false;
  follow(path_circle, 100);
  tracking = false;
  shakes = moving_said = 0;
  SAY("track 0"); SAY("pose nan nan 0 0 0 0 0 0 0 1 0 0 0 0 0 0 0 0");
  want_x = FX; want_y = FY;
  for (int i = 0; i < 40; i++) { cursor_asked = clock_ms + 33; advance(cursor_asked); heard_cursor(cursor_asked, i % 2 ? 200 : 700, 400); }
  CHECK(!shakes && !moving_said && ch[LIDS].to == 1 && fabs(ch[GX].to - look_x) < 1e-9, "track 0 said something, or movement took over the pose");
}

int main(void) {
  srand(7);
#define RUN(f) do { int was = failed; f(); printf("%s %s\n", failed == was ? "ok  " : "FAIL", #f); } while (0)
  RUN(springs); RUN(painting); RUN(parsing); RUN(gestures);
  return failed > 0;
}
