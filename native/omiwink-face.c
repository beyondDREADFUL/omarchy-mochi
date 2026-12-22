// The face, drawn outside Qt. Protocol 2.
//
// A Qt Quick window costs about 1 ms of CPU per frame however little of it
// changed, so a 60 fps animation in the bar used ~10% of a core. This helper
// owns a small surface over the widget's slot, moves the pose on springs,
// draws it in software and reads the cursor itself. Waking up costs more than
// drawing, so cursor reads, frames and Wayland events share their wakeups.
//
// stdin, one command per line. A malformed line changes nothing:
//   size PX                 face diameter, 14 to 24 (default 18)
//   place OUTPUT CX CY X Y  face centre in logical pixels on that output, and
//                           the output's own position in the layout
//   hide
//   color FACE EYES ACCENT HEART    #rrggbb or #aarrggbb
//   pose GX GY TILT SX SY EXPR PULSE WINK SMILE LIDS SPARK BUBBLES
//        BLUSH HEART ZZZ NOTE BANG MOUTH [SLOW]
//                           GX GY "nan nan": look at the pointer. SLOW slows
//                           the eyes down by that factor
//   blink N
//   track 0|1               1: moving the pointer takes over the pose
//   bored                   attention is off the pointer: perk up when it moves
//   pause | resume          stop / start reading the cursor
// stdout: "ready 2" once connected. While tracking: "moving" when the pointer
// starts to move, "still LX LY" 650 ms after it stops, with where it is from
// the face, "shake" and "rush". Exits when stdin closes.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include "fractional-scale-v1.h"
#include "viewporter.h"
#include "wlr-layer-shell-unstable-v1.h"

enum { BUFFERS = 4, MAX_OUTPUTS = 16 };
enum { STILL_MS = 650, PERK_MS = 220 };

static double clamp(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }
static double clamp01(double v) { return clamp(v, 0, 1); }

static double now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

// ------------------------------------------------------------------ pose

enum { GX, GY, TILT, SX, SY, EXPR, PULSE, WINK, SMILE, LIDS, SPARK, BUBBLES,
       BLUSH, HEART, ZZZ, NOTE, BANG, MOUTH, CHANNELS, BLINK = CHANNELS, ALL };

// Every channel is a spring: `speed` in rad/s, `zeta` 1 for no overshoot. The
// eyes lead and the head follows. `lo` and `hi` bound what is accepted and
// drawn, `reach` is how many of the face's 18 units it moves something.
static const struct { double speed, zeta, lo, hi, reach; } KIND[ALL] = {
  [GX] = { 28, .92, -1.2, 1.2, 2.5 }, [GY] = { 28, .92, -1.2, 1.2, 2.6 },
  [TILT] = { 18, .62, -30, 30, .16 },
  [SX] = { 19, .62, -2.6, 2.6, 1 }, [SY] = { 19, .62, -2.6, 2.6, 1 },
  [EXPR] = { 22, .75, -1.5, 1.5, .7 }, [PULSE] = { 20, .55, -2, 2, .7 },
  [WINK] = { 34, 1, -1, 1, 3.5 }, [SMILE] = { 27, 1, 0, 1, 3.5 }, [LIDS] = { 25, 1, 0, 1, 3.5 },
  [SPARK] = { 24, 1, 0, 1, 3 }, [BUBBLES] = { 17, 1, 0, 1, 3 },
  [BLUSH] = { 10, 1, 0, 1, 2 }, [HEART] = { 21, 1, 0, 1, 3 }, [ZZZ] = { 17, 1, 0, 1, 4 },
  [NOTE] = { 21, 1, 0, 1, 3 }, [BANG] = { 26, 1, 0, 1, 3 }, [MOUTH] = { 24, 1, 0, 1, 2 },
  [BLINK] = { 80, 1, 0, 1, 3.5 },
};
enum { BLINK_SHUT_MS = 112, BLINK_ALL_MS = 352, BLINK_OPEN_SPEED = 46 };

// `off` is the distance still to go, so 0 is settled.
static struct { double to, off, vel, speed; bool run; } ch[ALL];
static double aimed_at;  // when a target last changed
static double clock_ms, blink_at;  // when the springs were last moved, the blink's next turn
static int blink_loops;
static double px_per_unit = 1;     // device pixels per 1/18 face

// The spring's exact solution, so any time step is stable.
static void spring(double *x, double *v, double w, double z, double dt) {
  double e = exp(-z * w * dt), x0 = *x, v0 = *v;
  if (z < 1) {
    double d = w * sqrt(1 - z * z), c = cos(d * dt), s = sin(d * dt);
    *x = e * (x0 * c + (v0 + z * w * x0) / d * s);
    *v = e * (v0 * c - (w * w * x0 + z * w * v0) / d * s);
  } else {
    double b = v0 + w * x0;
    *x = e * (x0 + b * dt);
    *v = e * (v0 - w * b * dt);
  }
}

static double value(int i) { return clamp(ch[i].to + ch[i].off, KIND[i].lo, KIND[i].hi); }

static void aim_at(int i, double to, double speed) {
  if (!isfinite(to)) return;
  to = clamp(to, KIND[i].lo, KIND[i].hi);
  if (ch[i].to == to) return;
  ch[i].off += ch[i].to - to;
  aimed_at = clock_ms;
  ch[i].to = to;
  ch[i].run = true;
  // Arriving fast at a target that is near would run past it. Where that is
  // not allowed the spring is made stiff enough to stop in time.
  if (KIND[i].zeta >= 1 && ch[i].off * ch[i].vel <= 0 && ch[i].vel != 0)
    speed = clamp(fabs(ch[i].vel) / fmax(fabs(ch[i].off), 1e-6), speed, 2000);
  ch[i].speed = speed;
}
static void aim(int i, double to) { aim_at(i, to, KIND[i].speed); }

static inline bool animating(void) {
  for (int i = 0; i < ALL; i++) if (ch[i].run) return true;
  return blink_at > 0;
}

static void move_springs(double t) {
  double dt = (t - clock_ms) / 1e3;
  if (dt <= 0) return;
  clock_ms = t;
  for (int i = 0; i < ALL; i++) {
    if (!ch[i].run) continue;
    spring(&ch[i].off, &ch[i].vel, ch[i].speed, KIND[i].zeta, dt);
    // What is left is too small to see: done.
    if (hypot(ch[i].off, ch[i].vel / ch[i].speed) * KIND[i].reach * px_per_unit < .08) {
      ch[i].off = ch[i].vel = 0;
      ch[i].run = false;
    }
  }
}

// Moves everything to time t. Always called before a target changes.
static void advance(double t) {
  while (blink_at > 0 && blink_at <= t) {
    double at = blink_at;
    move_springs(at);
    if (ch[BLINK].to > 0) {
      aim_at(BLINK, 0, BLINK_OPEN_SPEED);
      blink_at = at + BLINK_ALL_MS - BLINK_SHUT_MS;
    } else if (--blink_loops > 0) {
      aim(BLINK, 1);
      blink_at = at + BLINK_SHUT_MS;
    } else blink_at = 0;
  }
  move_springs(t);
}

static void start_blink(int loops) {
  // One that is under way just goes on for longer.
  if (blink_at > 0) { blink_loops = blink_loops > loops ? blink_loops : loops; return; }
  blink_loops = loops;
  aim(BLINK, 1);
  blink_at = clock_ms + BLINK_SHUT_MS;
}

// Nobody is looking: be there already.
static void snap(void) {
  blink_at = 0;
  ch[BLINK].to = 0;
  for (int i = 0; i < ALL; i++) { ch[i].off = ch[i].vel = 0; ch[i].run = false; }
}

// ------------------------------------------------------------ what to show
//
// Hyprland redraws the screen for every update, however small, and that costs
// it 2 to 4 ms: far more than all the rest here. So there is one whenever the
// picture has moved enough to see, and none for less. The sparing way is for
// who wants fewer: from pose to pose like a sprite, where only a large move
// gets a drawing in between.
typedef struct {
  double gap;   // ms, at least this long between two updates
  double jump;  // px, moves up to here are made at once
  double step;  // px, less than this is not worth an update
  double rest;  // px, unless it is where things come to rest
} Pace;
#ifndef ALONE
#define ALONE { 140, 5, 1.3, .6 }    // on its own or following, which is all day
#define PLAYING { 90, 2.6, .8, .3 }  // reacting to someone, which is worth more
#endif
static const Pace alone = ALONE, playing = PLAYING, fluid = { 15, .25, .2, .12 };
static bool want_smooth = true, tracking;
static const Pace *pace(void) { return want_smooth ? &fluid : tracking ? &alone : &playing; }
#define LEAD_MS 55  // a drawing in between shows where things are this much later
enum { REST_MS = 220, LOOK_AHEAD_MS = 1500 };

static double drawn[ALL], picture[ALL];
static double last_draw = -1e9;

// How many device pixels two pictures are apart.
static double apart(const double *a, const double *b) {
  double d[ALL], most = 0;
  for (int i = 0; i < ALL; i++) {
    d[i] = fabs(a[i] - b[i]) * KIND[i].reach;
    if (i > SY) most = fmax(most, d[i]);
  }
  // These move the eyes together.
  most = fmax(most, hypot(d[GX], d[GY]) + hypot(d[SX], d[SY]) + d[TILT]);
  return most * px_per_unit;
}

// Whether an update `ahead` ms from now is worth it. Puts what it would show
// in `picture`.
static bool worth_drawing(double ahead) {
  for (int i = 0; i < ALL; i++) picture[i] = clamp(ch[i].to, KIND[i].lo, KIND[i].hi);
  double left = apart(picture, drawn);
  if (left <= pace()->jump) return left >= pace()->step || (left >= pace()->rest && clock_ms + ahead - aimed_at >= REST_MS);
  for (int i = 0; i < (want_smooth ? ALL : BLINK); i++) {
    double x = ch[i].off, v = ch[i].vel;
    if (ch[i].run) spring(&x, &v, ch[i].speed, KIND[i].zeta, (ahead + (want_smooth ? 0 : LEAD_MS)) / 1e3);
    picture[i] = clamp(ch[i].to + x, KIND[i].lo, KIND[i].hi);
  }
  return apart(picture, drawn) >= pace()->step;
}

// Milliseconds until the next update, or INFINITY when nothing is left to show.
static double next_update(double t) {
  for (double dt = fmax(0, last_draw + pace()->gap - t); dt < LOOK_AHEAD_MS; dt += 16)
    if (worth_drawing(dt)) return dt;
  return INFINITY;
}

// --------------------------------------------------------------- drawing
// All in units of 1/18 of the face, y down, 0 0 in its middle.

typedef struct { double r, g, b, a; } Color;
static Color face_color = { .9, .9, .91, 1 }, eye_color = { .12, .125, .16, 1 },
             accent_color = { .9, .9, .91, 1 }, heart_color = { .97, .46, .56, 1 };

static double length(double x, double y) { return sqrt(x * x + y * y); }

static double rounded_box(double x, double y, double w, double h, double r) {
  double qx = fabs(x) - w / 2 + r, qy = fabs(y) - h / 2 + r;
  return length(fmax(qx, 0), fmax(qy, 0)) + fmin(fmax(qx, qy), 0) - r;
}

static double segment(double px, double py, double ax, double ay, double bx, double by) {
  double dx = bx - ax, dy = by - ay, l = dx * dx + dy * dy;
  double t = l > 0 ? clamp01(((px - ax) * dx + (py - ay) * dy) / l) : 0;
  return length(px - ax - t * dx, py - ay - t * dy);
}

// Premultiplied source-over.
static void over(Color *d, Color s, double cover) {
  double a = s.a * cover;
  d->r = s.r * a + d->r * (1 - a);
  d->g = s.g * a + d->g * (1 - a);
  d->b = s.b * a + d->b * (1 - a);
  d->a = a + d->a * (1 - a);
}

static uint32_t pack(Color o) {
  return (uint32_t)(o.a * 255 + .5) << 24 | (uint32_t)(o.r * 255 + .5) << 16 |
         (uint32_t)(o.g * 255 + .5) << 8 | (uint32_t)(o.b * 255 + .5);
}
static Color unpack(uint32_t p) {
  return (Color){ (p >> 16 & 255) / 255.0, (p >> 8 & 255) / 255.0, (p & 255) / 255.0, (p >> 24) / 255.0 };
}

// The features sit on a ball that turns, so the leading eye narrows and the
// two move together a little. x y is where a feature rests.
enum { BALL = 8 };
typedef struct { double x, y, wide, tall; } Spot;
static Spot on_ball(double x, double y, double turn, double nod) {
  double z = sqrt(BALL * BALL - x * x - y * y), c = sqrt(1 - turn * turn), k = sqrt(1 - nod * nod);
  Spot s = { x * c + z * turn, y * k + z * nod, (z * c - x * turn) / z, (z * k - y * nod) / z };
  s.wide = clamp(s.wide, .35, 1.2);
  s.tall = clamp(s.tall, .35, 1.2);
  return s;
}

// Each prop's signed distance, around its own middle, about 6 units across.
static double heart_shape(double x, double y) {
  x = fabs(x) / 5.7;
  y = (2.9 - y) / 5.7;
  double d = x + y > 1 ? length(x - .25, y - .75) - .35355
    : fmin(length(x, y - 1), length(x - fmax(x + y, 0) / 2, y - fmax(x + y, 0) / 2)) * (x > y ? 1 : -1);
  return d * 5.7;
}
static double z_line;  // half as thick as its lines, in the z's own size
static double z_shape(double x, double y) {
  return fmin(fmin(segment(x, y, -1, -1, 1, -1), segment(x, y, 1, -1, -1, 1)), segment(x, y, -1, 1, 1, 1)) - z_line;
}
static double note_shape(double x, double y) {
  double hx = x + 1.15, hy = y - 2.05;
  double head = (length(hx * .94 - hy * .34, (hx * .34 + hy * .94) * 1.35) - 1.6) * .85;
  double flag = segment(x, y, .5, -2.7, 2.5, -.9) - .6;
  return fmin(fmin(head, segment(x, y, .0, 2, .0, -2.8) - .5), flag);
}
static double bang_wide, bang_bar, bang_all;  // width and dot, bar, everything
static double bang_shape(double x, double y) {
  return fmin(rounded_box(x, y + (bang_all - bang_bar) / 2, bang_wide, bang_bar, .55),
              rounded_box(x, y - (bang_all - bang_wide) / 2, bang_wide, bang_wide, .55));
}
static double spark_shape(double x, double y) {
  return fmin(rounded_box(x, y, 1.35, 5, .675), rounded_box(y, x, 1.35, 5, .675));
}

enum Shape { SHAPE_HEART, SHAPE_Z, SHAPE_NOTE, SHAPE_BANG, SHAPE_SPARK, SHAPE_BUBBLE };
static const double SPAN[] = { 3.4, 1.4, 3.6, 3.7, 2.6, 1 };  // how far each reaches from its middle
static double shape(enum Shape s, double x, double y) {
  switch (s) {
    case SHAPE_HEART: return heart_shape(x, y);
    case SHAPE_Z: return z_shape(x, y);
    case SHAPE_NOTE: return note_shape(x, y);
    case SHAPE_BANG: return bang_shape(x, y);
    case SHAPE_SPARK: return spark_shape(x, y);
    default: return length(x, y) - 1;
  }
}

static uint32_t *canvas;
static int canvas_n;
static double canvas_scale, canvas_cx, canvas_cy;
static bool draw_everywhere;  // for the tests: ignore the shortcuts below

// Draws a prop with its middle at x y, `size` times as large. What it covers
// of the head is cut free, or it would drown in it.
static void prop(enum Shape s, double x, double y, double size, double angle, double cover, Color color, bool cut) {
  if (cover <= 0) return;
  double scale = canvas_scale, c = cos(angle), sn = sin(angle), r = SPAN[s] * size + (cut ? .8 : 0) + .6 / scale;
  int n = canvas_n, x0 = 0, y0 = 0, x1 = n, y1 = n;
  if (!draw_everywhere) {
    x0 = (int)clamp((x - r + canvas_cx) * scale, 0, n);
    x1 = (int)clamp((x + r + canvas_cx) * scale + 1, 0, n);
    y0 = (int)clamp((y - r + canvas_cy) * scale, 0, n);
    y1 = (int)clamp((y + r + canvas_cy) * scale + 1, 0, n);
  }
  for (int j = y0; j < y1; j++) for (int i = x0; i < x1; i++) {
    double u = ((i + .5) / scale - canvas_cx - x) / size, w = ((j + .5) / scale - canvas_cy - y) / size;
    double d = shape(s, u * c - w * sn, u * sn + w * c) * size, a = cover * clamp01(.5 - d * scale);
    double gap = cut ? cover * clamp01(.5 - (d - .8) * scale) : 0;
    uint32_t *p = &canvas[j * n + i];
    if (a <= 0 && (gap <= 0 || !*p)) continue;
    Color o = unpack(*p);
    o.r *= 1 - gap; o.g *= 1 - gap; o.b *= 1 - gap; o.a *= 1 - gap;
    over(&o, color, a);
    *p = pack(o);
  }
}

// The nearest spot where a shape's middle line falls in the middle of a pixel.
static double crisp(double v, double middle) { return (floor((v + middle) * canvas_scale) + .5) / canvas_scale - middle; }

// As above for something `across` wide: rounded to whole pixels, and moved so
// that both its edges fall between two pixels.
static double crisp_width(double across) { return fmax(1, round(across * canvas_scale)) / canvas_scale; }
static double crisp_edge(double v, double middle, double across) {
  double half = across / 2;
  return round((v - half + middle) * canvas_scale) / canvas_scale - middle + half;
}

// Props grow out of the head's top right and rise into the corner. x y is the
// spot in the corner, `size` how large it is there.
static void corner(enum Shape s, double v, double x, double y, double size, Color color) {
  double small = .45 + .55 * v, away = 1 - v;
  prop(s, x - 1.6 * away, y + 2.4 * away, size * small, 0, clamp01(v * 2.2), color, true);
}

// A z between whole pixels, `across` in all.
static void corner_z(double v, double x, double y, double across) {
  double w = crisp_width(across), line = 1 / canvas_scale;
  z_line = .56 * line / ((w - line) / 2);
  corner(SHAPE_Z, v, crisp_edge(x, canvas_cx, w), crisp_edge(y, canvas_cy, w), (w - line) / 2, accent_color);
}

static uint32_t flat;  // the head's colour, packed
static void fill_head(double sx, double sy, double xs, double ys) {
  double scale = canvas_scale;
  int n = canvas_n;
  flat = pack((Color){ face_color.r * face_color.a, face_color.g * face_color.a, face_color.b * face_color.a, face_color.a });
  for (int j = 0; j < n; j++) {
    double fy = ((j + .5) / scale - canvas_cy - sy) / ys, room = (9 + .8 / scale) * (9 + .8 / scale) - fy * fy;
    if (room <= 0) continue;
    // Where this row enters and leaves the head, and between them the part
    // that is covered whole.
    double most = sqrt(room) * xs, deep = (9 - .8 / scale) * (9 - .8 / scale) - fy * fy, whole = deep > 0 ? sqrt(deep) * xs : -1;
    double mid = canvas_cx + sx;
    int x0 = (int)clamp((mid - most) * scale, 0, n), x1 = (int)clamp((mid + most) * scale + 1, 0, n);
    int w0 = whole < 0 ? x1 : (int)clamp((mid - whole) * scale + 1, x0, x1), w1 = whole < 0 ? x1 : (int)clamp((mid + whole) * scale, w0, x1);
    uint32_t *row = canvas + j * n;
    for (int i = x0; i < x1; i++) {
      if (i == w0) for (; i < w1; i++) row[i] = flat;
      if (i >= x1) break;
      double fx = ((i + .5) / scale - mid) / xs, cover = clamp01(.5 - (length(fx, fy) - 9) * scale), a = face_color.a * cover;
      if (a > 0) row[i] = pack((Color){ face_color.r * a, face_color.g * a, face_color.b * a, a });
    }
  }
}

// How the head is moved, stretched and turned.
typedef struct { double x, y, xs, ys, c, s; } Part;
enum Feature { FEATURE_BOX, FEATURE_ARC, FEATURE_CHEEK };

// Draws one feature, `w` by `h` to each side of its spot, on the head.
static void feature(const Part *p, enum Feature kind, Spot at, double w, double h, double r, const double *arc, Color color, double strength) {
  double scale = canvas_scale, c = p->c, s = p->s;
  int n = canvas_n, x0 = 0, x1 = n, y0 = 0, y1 = n;
  if (!draw_everywhere) {
    double out = r + .6 / scale, ww = (kind == FEATURE_ARC ? (w + out) * at.wide : w) + out, hh = h + out;
    double x = (at.x * c + at.y * s) * p->xs + p->x + canvas_cx, y = (at.y * c - at.x * s) * p->ys + p->y + canvas_cy;
    double dx = (fabs(c) * ww + fabs(s) * hh) * p->xs, dy = (fabs(s) * ww + fabs(c) * hh) * p->ys;
    x0 = (int)clamp((x - dx) * scale, 0, n); x1 = (int)clamp((x + dx) * scale + 1, 0, n);
    y0 = (int)clamp((y - dy) * scale, 0, n); y1 = (int)clamp((y + dy) * scale + 1, 0, n);
  }
  double corner = fmin(w, h);
  for (int j = y0; j < y1; j++) for (int i = x0; i < x1; i++) {
    uint32_t *to = &canvas[j * n + i];
    double fx = ((i + .5) / scale - canvas_cx - p->x) / p->xs, fy = ((j + .5) / scale - canvas_cy - p->y) / p->ys;
    double u = fx * c - fy * s - at.x, v = fx * s + fy * c - at.y, a;
    if (kind == FEATURE_CHEEK) a = fmin(1, 1.6 * (1 - u * u / (w * w) - v * v / (h * h)));
    else {
      double d = 1e9;
      if (kind == FEATURE_BOX) d = rounded_box(u, v, 2 * w, 2 * h, corner);
      else for (int k = 0; k < 8; k++) d = fmin(d, segment(u / at.wide, v, (k / 4.0 - 1) * w, arc[k], ((k + 1) / 4.0 - 1) * w, arc[k + 1]));
      a = clamp01(.5 - (d - r) * scale);
    }
    if (a <= 0) continue;
    a *= strength;
    Color o = { face_color.r * face_color.a, face_color.g * face_color.a, face_color.b * face_color.a, face_color.a };
    if (*to != flat) {
      a *= clamp01(.5 - (length(fx, fy) - 9) * scale);
      if (a <= 0) continue;
      o = unpack(*to);
    }
    over(&o, color, a);
    *to = pack(o);
  }
}

static bool use_picture;  // else where the springs are
static void paint(uint32_t *px, int n, double scale, double cx, double cy) {
  double v[ALL];
  for (int i = 0; i < ALL; i++) v[i] = use_picture ? picture[i] : value(i);
  canvas = px; canvas_n = n; canvas_scale = scale; canvas_cx = cx; canvas_cy = cy;
  memset(px, 0, (size_t)n * n * 4);

  double rad = -v[TILT] * M_PI / 180, c = cos(rad), s = sin(rad);
  double xs = 1 - v[PULSE] * .035, ys = 1 + v[PULSE] * .068, smile = v[SMILE], mouth = v[MOUTH];
  double turn = v[GX] * .33, nod = v[GY] * .343;
  // The first half of a smile shuts the eye, the second bends it.
  double bend = clamp01(smile * 2 - 1), arc_r = .495 + .18 * bend, qy[9];
  for (int i = 0; i < 9; i++) qy[i] = -4 * bend * 2 * (i / 8.0) * (1 - i / 8.0);
  Spot eye[2], cheek[2], lip = on_ball(0, 5.5, turn, nod * .8);
  double ew[2], eh[2];
  for (int i = 0; i < 2; i++) {
    double shut = fmax(fmax(v[BLINK], v[LIDS]), fmax(fmin(1, smile * 2), i ? v[WINK] : -v[WINK]));
    eye[i] = on_ball(i ? 3.15 : -3.15, 0, turn, nod);
    eye[i].y -= .7 * mouth;  // makes room
    cheek[i] = on_ball(i ? 5.7 : -5.7, 3.9, turn, nod);
    // Shut, a lid or an arc falls on whole pixels instead of between two, and
    // the arcs stay clear of each other.
    double apart = crisp(3.15, cx);
    if (apart < 2.68 + .7 / scale) apart += 1 / scale;
    eye[i].y += shut * crisp(0, cy);
    eye[i].x += bend * (i ? apart - 3.15 : 3.15 - apart);
    ew[i] = 18 * (.17 + .04 * shut) * eye[i].wide;
    eh[i] = 18 * (.36 + .07 * v[EXPR]) * (1 - shut) * eye[i].tall + 18 * .055 * shut;
  }
  double mw = (1.3 + 1.5 * mouth) * lip.wide, mh = (.9 + 2.3 * mouth) * lip.tall, mc = clamp01(mouth * 3);

  fill_head(v[SX], v[SY], xs, ys);
  Part part = { v[SX], v[SY], xs, ys, c, s };
  for (int e = 0; e < 2 && v[BLUSH] > 0; e++)
    feature(&part, FEATURE_CHEEK, cheek[e], 2.3 * cheek[e].wide, 1.6 * cheek[e].tall, 0, NULL, heart_color, .8 * v[BLUSH]);
  for (int e = 0; e < 2; e++) {
    if (smile <= .5) feature(&part, FEATURE_BOX, eye[e], ew[e] / 2, eh[e] / 2, 0, NULL, eye_color, 1);
    else {
      eye[e].y += .405 * bend;
      feature(&part, FEATURE_ARC, eye[e], 1.395 + .605 * bend, 2, arc_r, qy, eye_color, 1);
    }
  }
  if (mc > 0) feature(&part, FEATURE_BOX, lip, mw / 2, mh / 2, 0, NULL, eye_color, mc);

  // These stay put while the head moves.
  double spark = v[SPARK];
  if (spark > 0) prop(SHAPE_SPARK, 9.5, 1 - spark - 9.5, .55 + .45 * spark, -(1 - spark) * M_PI / 4, spark, accent_color, false);
  for (int k = 0; k < 2 && v[BUBBLES] > 0; k++) {
    double p = clamp01(v[BUBBLES] * 1.6 - k * .6), r = k ? 1.6 : 1;
    prop(SHAPE_BUBBLE, 6 + k * 3 + r, 5 - k * 2.8 - p * 2 - 12 + r, r, 0, p, face_color, false);
  }
  if (v[HEART] > 0) corner(SHAPE_HEART, v[HEART], crisp(9.7, cx), crisp(-9.8, cy), 1, heart_color);
  if (v[NOTE] > 0) corner(SHAPE_NOTE, v[NOTE], crisp(9.8, cx), crisp(-9.6, cy), 1, accent_color);
  if (v[BANG] > 0) {
    bang_wide = crisp_width(1.9);
    bang_bar = crisp_width(4);
    bang_all = bang_bar + crisp_width(1) + bang_wide;
    corner(SHAPE_BANG, v[BANG], crisp_edge(9.6, cx, bang_wide), crisp_edge(-9.5, cy, bang_all), 1, accent_color);
  }
  if (v[ZZZ] > 0) {
    corner_z(clamp01(v[ZZZ] * 1.6), 5.3, -9.2, 3.7);
    corner_z(clamp01(v[ZZZ] * 1.6 - .6), 10.7, -10.9, 5);
  }
}

// --------------------------------------------------------------- wayland

static struct wl_display *display;
static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct zwlr_layer_shell_v1 *layer_shell;
static struct wp_viewporter *viewporter;
static struct wp_fractional_scale_manager_v1 *scale_manager;
static struct { struct wl_output *out; uint32_t id; char name[64]; double refresh; } outputs[MAX_OUTPUTS];

static struct wl_surface *surface;
static struct zwlr_layer_surface_v1 *layer;
static struct wp_viewport *viewport;
static struct wp_fractional_scale_v1 *fractional;
static struct wl_callback *frame;
static double frame_asked = -1e9;  // when `frame` was requested
static bool configured, dirty, starved;
static struct wl_output *shown_on;
static int scale120 = 120;

static struct { struct wl_buffer *buf; uint32_t *px; bool busy; } bufs[BUFFERS];
static void *pool_mem;
static size_t pool_len;
static int buf_n;

static bool want_shown, place_changed;
static char want_output[64];
static double want_x, want_y, output_x, output_y, want_size = 18;
static int surface_size;  // logical pixels, room for the props included

// Wakeups land on the screen's refresh grid, halfway between two refreshes so
// that a late one still makes the next.
static double refresh_ms = 1000 / 60.0, grid;
static double on_grid(double t) { return grid + ceil((t - grid) / refresh_ms - .3) * refresh_ms; }

static void nop() {}

static void die(const char *why) {
  fprintf(stderr, "%s\n", why);
  exit(1);
}

static void drop_buffers(void) {
  for (int i = 0; i < BUFFERS; i++) {
    if (bufs[i].buf) wl_buffer_destroy(bufs[i].buf);
    bufs[i].buf = NULL;
    bufs[i].busy = false;
  }
  if (pool_mem) munmap(pool_mem, pool_len);
  pool_mem = NULL;
  buf_n = 0;
}

static void released(void *d, struct wl_buffer *b) { *(bool *)d = starved = false; }
static const struct wl_buffer_listener buffer_events = { released };

static void make_buffers(int n) {
  drop_buffers();
  size_t one = (size_t)n * n * 4;
  pool_len = one * BUFFERS;
  int fd = memfd_create("omiwink", MFD_CLOEXEC);
  if (fd < 0 || ftruncate(fd, pool_len) < 0) die("no shared memory");
  pool_mem = mmap(NULL, pool_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (pool_mem == MAP_FAILED) die("no shared memory");
  struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, pool_len);
  for (int i = 0; i < BUFFERS; i++) {
    bufs[i].px = (uint32_t *)((char *)pool_mem + one * i);
    bufs[i].buf = wl_shm_pool_create_buffer(pool, one * i, n, n, n * 4, WL_SHM_FORMAT_ARGB8888);
    wl_buffer_add_listener(bufs[i].buf, &buffer_events, &bufs[i].busy);
  }
  wl_shm_pool_destroy(pool);
  close(fd);
  buf_n = n;
}

static void hide_surface(void) {
  if (frame) wl_callback_destroy(frame);
  if (fractional) wp_fractional_scale_v1_destroy(fractional);
  if (viewport) wp_viewport_destroy(viewport);
  if (layer) zwlr_layer_surface_v1_destroy(layer);
  if (surface) wl_surface_destroy(surface);
  frame = NULL; fractional = NULL; viewport = NULL; layer = NULL; surface = NULL;
  configured = starved = false;
  shown_on = NULL;
  drop_buffers();
}

static void on_configure(void *d, struct zwlr_layer_surface_v1 *l, uint32_t serial, uint32_t w, uint32_t h) {
  zwlr_layer_surface_v1_ack_configure(l, serial);
  configured = dirty = true;
}
static void on_closed(void *d, struct zwlr_layer_surface_v1 *l) { hide_surface(); }
static const struct zwlr_layer_surface_v1_listener layer_events = { on_configure, on_closed };

static void on_scale(void *d, struct wp_fractional_scale_v1 *f, uint32_t s) {
  if (s && s <= 120 * 8 && (int)s != scale120) { scale120 = s; dirty = true; }
}
static const struct wp_fractional_scale_v1_listener scale_events = { on_scale };

static void on_frame(void *d, struct wl_callback *cb, uint32_t t) {
  wl_callback_destroy(cb);
  frame = NULL;
  // It says when the screen refreshed, on the same clock.
  uint32_t ago = (uint32_t)(uint64_t)now_ms() - t;
  if (ago < 1000) grid = now_ms() - ago + refresh_ms / 2;
}
static const struct wl_callback_listener frame_events = { on_frame };

static double margin(double centre) { return floor(centre - surface_size / 2.0); }
static void set_margins(void) {
  zwlr_layer_surface_v1_set_margin(layer, (int)margin(want_y), 0, 0, (int)margin(want_x));
}

// Brings the surface in line with the last size / place / hide.
static void sync_surface(void) {
  struct wl_output *out = NULL;
  int size = 2 * (int)ceil(want_size * 14 / 18 - 1e-6);
  double refresh = 0;
  place_changed = false;
  for (int i = 0; i < MAX_OUTPUTS && want_shown; i++)
    if (outputs[i].out && !strcmp(outputs[i].name, want_output)) { out = outputs[i].out; refresh = outputs[i].refresh; }
  if (out != shown_on || !out || size != surface_size) hide_surface();
  if (!out) return;
  if (refresh > 0) refresh_ms = refresh;
  dirty = true;
  if (layer) { set_margins(); return; }

  surface_size = size;
  surface = wl_compositor_create_surface(compositor);
  layer = zwlr_layer_shell_v1_get_layer_surface(layer_shell, surface, out, ZWLR_LAYER_SHELL_V1_LAYER_TOP, "mochi");
  zwlr_layer_surface_v1_add_listener(layer, &layer_events, NULL);
  zwlr_layer_surface_v1_set_size(layer, size, size);
  zwlr_layer_surface_v1_set_anchor(layer, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
  zwlr_layer_surface_v1_set_exclusive_zone(layer, -1);  // measured from the screen edge, over the bar
  set_margins();
  // No input: hover, clicks and drags belong to the bar underneath.
  struct wl_region *none = wl_compositor_create_region(compositor);
  wl_surface_set_input_region(surface, none);
  wl_region_destroy(none);
  viewport = wp_viewporter_get_viewport(viewporter, surface);
  wp_viewport_set_destination(viewport, size, size);
  fractional = wp_fractional_scale_manager_v1_get_fractional_scale(scale_manager, surface);
  wp_fractional_scale_v1_add_listener(fractional, &scale_events, NULL);
  wl_surface_commit(surface);
  shown_on = out;
}

enum { FRAME_CHECK_MS = 250, FRAME_LATE_MS = 150 };

// A frame callback is only asked for now and then. When one stays out, the
// screen is asleep or the face is covered, and drawing waits for it.
static bool stalled(double t) { return frame && t - frame_asked > FRAME_LATE_MS; }

static bool no_buffer(void) {
  for (int b = 0; b < BUFFERS; b++) if (!bufs[b].busy) return false;
  return true;
}

static void draw(double t) {
  int n = (surface_size * scale120 + 60) / 120, b = 0;
  if (n != buf_n) make_buffers(n);
  while (b < BUFFERS && bufs[b].busy) b++;
  if (b == BUFFERS) { starved = dirty = true; return; }
  double unit = want_size / 18;
  memcpy(drawn, picture, sizeof drawn);
  use_picture = true;
  paint(bufs[b].px, n, (double)n / surface_size * unit, (want_x - margin(want_x)) / unit, (want_y - margin(want_y)) / unit);
  bufs[b].busy = true;
  if (!frame && t - frame_asked > FRAME_CHECK_MS) {
    frame = wl_surface_frame(surface);
    wl_callback_add_listener(frame, &frame_events, NULL);
    frame_asked = t;
  }
  wl_surface_attach(surface, bufs[b].buf, 0, 0);
  wl_surface_damage_buffer(surface, 0, 0, n, n);
  wl_surface_commit(surface);
  dirty = false;
  last_draw = t;
}

static void output_name(void *d, struct wl_output *o, const char *name) {
  snprintf(outputs[(intptr_t)d].name, sizeof outputs[0].name, "%s", name);
}
static void output_mode(void *d, struct wl_output *o, uint32_t flags, int32_t w, int32_t h, int32_t mhz) {
  if (flags & WL_OUTPUT_MODE_CURRENT && mhz >= 10000) outputs[(intptr_t)d].refresh = 1e6 / mhz;
}
static void output_done(void *d, struct wl_output *o) { if (want_shown) place_changed = true; }
static const struct wl_output_listener output_events = {
  .geometry = (void *)nop, .mode = output_mode, .done = output_done, .scale = (void *)nop,
  .name = output_name, .description = (void *)nop,
};

static void on_global(void *d, struct wl_registry *r, uint32_t id, const char *i, uint32_t v) {
#define BIND(var, iface, ver) if (!strcmp(i, iface.name)) var = wl_registry_bind(r, id, &iface, ver)
  if (!strcmp(i, "wl_compositor") && v >= 4) compositor = wl_registry_bind(r, id, &wl_compositor_interface, 4);
  BIND(shm, wl_shm_interface, 1);
  BIND(layer_shell, zwlr_layer_shell_v1_interface, 1);
  BIND(viewporter, wp_viewporter_interface, 1);
  BIND(scale_manager, wp_fractional_scale_manager_v1_interface, 1);
  if (strcmp(i, "wl_output") || v < 4) return;
  for (intptr_t k = 0; k < MAX_OUTPUTS; k++) if (!outputs[k].out) {
    outputs[k].out = wl_registry_bind(r, id, &wl_output_interface, 4);
    outputs[k].id = id;
    wl_output_add_listener(outputs[k].out, &output_events, (void *)k);
    return;
  }
}
static void on_global_remove(void *d, struct wl_registry *r, uint32_t id) {
  for (int k = 0; k < MAX_OUTPUTS; k++) if (outputs[k].out && outputs[k].id == id) {
    if (shown_on == outputs[k].out) hide_surface();
    wl_output_release(outputs[k].out);
    memset(&outputs[k], 0, sizeof outputs[k]);
  }
}
static const struct wl_registry_listener registry_events = { on_global, on_global_remove };

// -------------------------------------------------------------- gestures

enum { SHAKE = 1, RUSH = 2 };
// The face sits above browser tabs, where quick moves end all day. A rush is
// faster than those and stops at the face itself.
#define RUSH_SPEED 3.5  // px per ms at its fastest
enum { SHAKE_TURNS = 5, SHAKE_MS = 900, SHAKE_SWING = 50, SHAKE_REST_MS = 4000,
       RUSH_NEAR = 28, RUSH_HIGH = 16, RUSH_FROM = 250, RUSH_MS = 350, RUSH_REST_MS = 60000, RUSH_LATE_MS = 300, TRAIL = 24 };
static struct {
  int dir, turns;                      // way of the current swing, turns so far
  double at[SHAKE_TURNS];              // when the last ones were
  double top, top_at, from, up, up_top;  // furthest point, where the swing began, vertical travel
  struct { double t, x, y; } trail[TRAIL];
  int n;
  double shake_after, rush_after;
} hand;

static void forget_hand(void) { hand.dir = hand.turns = hand.n = 0; }

// Takes one cursor sample and the face's centre, and says what it completes.
static int gesture(double t, double x, double y, double fx, double fy) {
  int found = 0;
  if (hand.n && t - hand.trail[hand.n - 1].t > 400) forget_hand();
  if (hand.n == TRAIL) memmove(hand.trail, hand.trail + 1, --hand.n * sizeof hand.trail[0]);
  double px = hand.n ? hand.trail[hand.n - 1].x : x, py = hand.n ? hand.trail[hand.n - 1].y : y;
  double pt = hand.n ? hand.trail[hand.n - 1].t : t;
  hand.trail[hand.n].t = t; hand.trail[hand.n].x = x; hand.trail[hand.n++].y = y;

  // Shake: swings that are quick, wide enough to be meant, and flat, so that
  // drawing circles is not one.
  hand.up += fabs(y - py);
  if (!hand.dir) {
    if (x != px) { hand.dir = x > px ? 1 : -1; hand.from = px; hand.top = x; hand.top_at = t; hand.up_top = hand.up = fabs(y - py); }
  } else if ((x - hand.top) * hand.dir > 0) {
    hand.top = x; hand.top_at = t; hand.up_top = hand.up;
  } else if ((hand.top - x) * hand.dir > SHAKE_SWING / 2) {
    double wide = fabs(hand.top - hand.from);
    if (wide < SHAKE_SWING || hand.up_top > .6 * wide) hand.turns = 0;
    else {
      memmove(hand.at, hand.at + 1, sizeof hand.at - sizeof hand.at[0]);
      hand.at[SHAKE_TURNS - 1] = hand.top_at;
      hand.turns++;
    }
    hand.dir = -hand.dir;
    hand.from = hand.top;
    hand.up -= hand.up_top;
    hand.top = x; hand.top_at = t; hand.up_top = hand.up;
    if (hand.turns >= SHAKE_TURNS && hand.at[SHAKE_TURNS - 1] - hand.at[0] <= SHAKE_MS) {
      if (t >= hand.shake_after) { found |= SHAKE; hand.shake_after = t + SHAKE_REST_MS; }
      hand.turns = 0;
    }
  }
  if (hand.dir && t - hand.top_at > 400) hand.dir = hand.turns = 0;

  // Rush: came a long way straight at the face, and stops on it.
  double left = hypot(x - fx, y - fy);
  if (left < RUSH_NEAR && fabs(y - fy) < RUSH_HIGH && t > pt && t >= hand.rush_after) {
    double now = hypot(x - px, y - py) / (t - pt), best = 0, came = 0;
    for (int i = 1; i < hand.n; i++) {
      if (t - hand.trail[i - 1].t > RUSH_MS) continue;
      double dt = hand.trail[i].t - hand.trail[i - 1].t;
      if (dt > 0) best = fmax(best, hypot(hand.trail[i].x - hand.trail[i - 1].x, hand.trail[i].y - hand.trail[i - 1].y) / dt);
      came = fmax(came, hypot(hand.trail[i - 1].x - fx, hand.trail[i - 1].y - fy) - left);
    }
    if (came > RUSH_FROM && best > RUSH_SPEED && now < best * .12) { found |= RUSH; hand.rush_after = t + RUSH_REST_MS; }
  }
  return found;
}

// ---------------------------------------------------------------- cursor

static struct sockaddr_un hypr = { .sun_family = AF_UNIX };
static bool paused = true, moving, have_last;
static bool bored;
static double perk_until, untracked_at = -1e9;
static bool free_gaze = true;  // no pose is steering the eyes
static double last_x, last_y, last_at, look_x, look_y, moved_at = -1e9, next_poll, still_at;
static int cursor_fd = -1, failures;
static double cursor_asked;
enum { REPLY_LATE_MS = 1000 };

static void say(const char *s) {
  puts(s);
  fflush(stdout);
}

static void drop_question(void) {
  if (cursor_fd >= 0) close(cursor_fd);
  cursor_fd = -1;
}

static void cursor_failed(double t) {
  drop_question();
  if (failures < 5) failures++;
  next_poll = t + (60 << failures);
}

// Asking and hearing back are apart, so that waiting for the reply does not
// cost a wakeup of its own while there are frames to draw anyway.
static void ask_cursor(double t) {
  drop_question();
  cursor_fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
  cursor_asked = t;
  if (cursor_fd < 0 || connect(cursor_fd, (void *)&hypr, sizeof hypr) || send(cursor_fd, "cursorpos", 9, MSG_NOSIGNAL) != 9)
    cursor_failed(t);
}

// Points the eyes at the pointer: fully turned from LOOK_FULL pixels away,
// less when it is closer, straight ahead with it on the face.
enum { LOOK_FULL = 60 };
#ifndef FOLLOW_SPEED
#define FOLLOW_SPEED 17
#endif
static void look(void) {
  if (!have_last) return;
  double dx = last_x - output_x - want_x, dy = last_y - output_y - want_y;
  double r = fmax(LOOK_FULL, hypot(dx, dy));
  look_x = dx / r;
  look_y = dy / r;
  if (!free_gaze) return;
  // Softer than a glance, so that one reading of the pointer runs into the next.
  aim_at(GX, look_x, FOLLOW_SPEED);
  aim_at(GY, look_y, FOLLOW_SPEED);
}

// How long the pointer can be left alone: long while it rests or the eyes
// hardly turn for it, short while it is up to something.
static double poll_after(double t, double turned, double speed) {
  double quiet = t - moved_at;
  if (quiet > 0) return quiet > 3000 ? 200 : tracking || free_gaze ? clamp(quiet / 3, 50, 125) : 125;
  if (!tracking && !free_gaze) return 100;
  if (hand.turns && cursor_asked - hand.at[SHAKE_TURNS - 1] < 350) return 33;
  return clamp(50 * .5 / fmax(turned, 1e-3), 33, want_smooth ? 50 : speed > .3 ? 50 : 90);
}

static void heard_cursor(double t, double x, double y) {
  bool first = !have_last, moved = have_last && (x != last_x || y != last_y);
  double dt = fmax(1, cursor_asked - last_at), speed = hypot(x - last_x, y - last_y) / dt, was_x = look_x, was_y = look_y;
  last_x = x;
  last_y = y;
  last_at = cursor_asked;
  have_last = true;
  failures = 0;
  if (moved && tracking) free_gaze = true;
  if (first || moved) look();
  if (moved) moved_at = t;
  if (moved && tracking) {
    if (bored) perk_until = t + PERK_MS;
    bored = false;
    bool perk = t < perk_until;
    for (int i = TILT; i < CHANNELS; i++)
      aim(i, i == TILT ? 4 * look_x : i == SX ? .6 * look_x : !perk ? 0 : i == EXPR ? .9 : i == PULSE ? .7 : i == SY ? -.8 : 0);
    still_at = t + STILL_MS;
    if (!moving) say("moving");
    moving = true;
  }
  // Arriving on the face turns tracking off (hover) before the rush is over.
  if (tracking || t - untracked_at < RUSH_LATE_MS) {
    int g = gesture(cursor_asked, x, y, output_x + want_x, output_y + want_y);
    if ((g & SHAKE) && tracking) say("shake");
    if (g & RUSH) say("rush");
  }
  next_poll = cursor_asked + poll_after(t, hypot(look_x - was_x, look_y - was_y) * 2.5 * px_per_unit * 50 / dt, speed);
}

// Takes the reply if it is there.
static void hear_cursor(double t) {
  char b[64];
  double x, y;
  if (cursor_fd < 0) return;
  ssize_t n = recv(cursor_fd, b, sizeof b - 1, MSG_DONTWAIT);
  if (n < 0 && (errno == EAGAIN || errno == EINTR)) {
    if (t - cursor_asked > REPLY_LATE_MS) cursor_failed(t);
    return;
  }
  b[n > 0 ? n : 0] = 0;
  if (sscanf(b, "%lf , %lf", &x, &y) != 2 || !(fabs(x) < 1e6 && fabs(y) < 1e6)) { cursor_failed(t); return; }
  drop_question();
  advance(t);
  heard_cursor(t, x, y);
}

// -------------------------------------------------------------- commands

static bool parse_color(const char *s, Color *c) {
  size_t n = strlen(s);
  if (*s != '#' || (n != 7 && n != 9) || strspn(s + 1, "0123456789abcdefABCDEF") != n - 1) return false;
  uint32_t v = strtoul(s + 1, NULL, 16);
  *c = (Color){ (v >> 16 & 255) / 255.0, (v >> 8 & 255) / 255.0, (v & 255) / 255.0, n == 9 ? (v >> 24) / 255.0 : 1 };
  return true;
}

// Reads up to `most` numbers that fill the rest of the line. -1: something else.
static int numbers(const char *s, double *to, int most) {
  int n = 0;
  for (char *e; ; s = e) {
    s += strspn(s, " \t\r");
    if (!*s) return n;
    if (n == most) return -1;
    to[n++] = strtod(s, &e);
    if (e == s || !strchr(" \t\r", *e)) return -1;
  }
}

// Everything is read before anything changes.
static void command(char *line, double t) {
  double p[CHANNELS + 1];
  size_t w = strcspn(line, " \t\r");
  char *rest = line + w;
#define IS(name) (w == sizeof name - 1 && !memcmp(line, name, w))
  if (IS("pose")) {
    int n = numbers(rest, p, CHANNELS + 1);
    if (n < CHANNELS) return;
    double slow = n > CHANNELS ? p[CHANNELS] : 1;
    bool at_pointer = isnan(p[GX]) && isnan(p[GY]);
    for (int i = at_pointer ? TILT : GX; i < CHANNELS; i++) if (!isfinite(p[i])) return;
    if (!(slow > 0 && slow < 1e3)) return;
    advance(t);
    free_gaze = at_pointer;
    if (free_gaze) { p[GX] = look_x; p[GY] = look_y; }
    perk_until = 0;
    for (int i = 0; i < CHANNELS; i++) aim_at(i, p[i], KIND[i].speed / (i <= GY ? fmax(slow, .5) : 1));
  } else if (IS("place")) {
    char name[64];
    int used = 0;
    if (sscanf(rest, " %63s%n", name, &used) != 1 || !strchr(" \t", rest[used])) return;
    if (numbers(rest + used, p, 4) != 4) return;
    for (int i = 0; i < 4; i++) if (!(fabs(p[i]) < 1e5)) return;
    advance(t);
    strcpy(want_output, name);
    want_x = p[0];
    want_y = p[1];
    output_x = p[2];
    output_y = p[3];
    // Reading is paused until the pointer moves, so find it once up front.
    if (!have_last && cursor_fd < 0) ask_cursor(t);
    look();
    want_shown = place_changed = true;
  } else if (IS("size")) {
    if (numbers(rest, p, 1) != 1 || !isfinite(p[0])) return;
    p[0] = clamp(p[0], 14, 24);
    if (p[0] != want_size) place_changed = true;
    want_size = p[0];
  } else if (IS("smooth")) {
    if (numbers(rest, p, 1) == 1 && (p[0] == 0 || p[0] == 1)) want_smooth = p[0] == 1;
  } else if (IS("color")) {
    char s[4][16], more;
    Color c[4];
    if (sscanf(rest, " %15s %15s %15s %15s %c", s[0], s[1], s[2], s[3], &more) != 4) return;
    for (int i = 0; i < 4; i++) if (!parse_color(s[i], &c[i])) return;
    face_color = c[0];
    eye_color = c[1];
    accent_color = c[2];
    heart_color = c[3];
    dirty = true;
  } else if (IS("blink")) {
    if (numbers(rest, p, 1) != 1 || !isfinite(p[0])) return;
    advance(t);
    start_blink((int)clamp(p[0], 1, 5));
  } else if (IS("track")) {
    if (numbers(rest, p, 1) != 1 || (p[0] != 0 && p[0] != 1)) return;
    if (tracking == (p[0] == 1)) return;
    tracking = p[0] == 1;
    if (tracking) { forget_hand(); next_poll = fmin(next_poll, t); return; }
    untracked_at = t;
    moving = bored = false;
    if (!perk_until) return;
    // Nothing else would end it.
    advance(t);
    perk_until = 0;
    aim(EXPR, 0); aim(PULSE, 0); aim(SY, 0);
  } else if (numbers(rest, p, 0)) {
    return;
  } else if (IS("hide")) {
    want_shown = false;
    place_changed = true;
  } else if (IS("bored")) {
    bored = true;
  } else if (IS("pause")) {
    paused = true;
    // The last position is kept, so that the movement that wakes us counts.
    if (have_last) drop_question();
  } else if (IS("resume")) {
    if (paused) next_poll = t;
    paused = false;
  }
}

static char in[4096];
static size_t in_len;
static bool in_skip;  // in a line that is too long, up to its end

// Runs the complete lines in `in`, which just grew.
static void run_lines(double t) {
  char *s = in, *nl;
  while ((nl = memchr(s, '\n', in + in_len - s))) {
    *nl = 0;
    if (!in_skip && strlen(s) == (size_t)(nl - s)) command(s, t);
    in_skip = false;
    s = nl + 1;
  }
  in_len -= s - in;
  memmove(in, s, in_len);
  if (in_len == sizeof in) { in_len = 0; in_skip = true; }
}

// ------------------------------------------------------------------ loop

// Within this long, no answer or event is worth a wakeup of its own.
enum { DEAF_MS = 130, REPLY_MS = 40, SETTLE_MS = 40 };

static void read_wayland(void) {
  while (wl_display_prepare_read(display) != 0)
    if (wl_display_dispatch_pending(display) < 0) die("Wayland connection lost");
  // Does not block when there is nothing.
  if (wl_display_read_events(display) < 0 || wl_display_dispatch_pending(display) < 0) die("Wayland connection lost");
}

// Does what is due at t and returns when to be back.
static double tick(double t) {
  double wake = INFINITY;
  if (place_changed) sync_surface();
  px_per_unit = want_size / 18 * scale120 / 120;

  // Timers a few ms ahead go now rather than in a wakeup of their own.
  double soon = refresh_ms * .4;
  hear_cursor(t);
  if (!paused && surface && cursor_fd < 0 && t >= next_poll - soon) ask_cursor(t);
  if (perk_until && t >= perk_until - soon) {
    perk_until = 0;
    if (moving) { advance(t); aim(EXPR, 0); aim(PULSE, 0); aim(SY, 0); }
  }
  if (moving && t >= still_at - soon) {
    moving = false;
    printf("still %.3f %.3f\n", look_x, look_y);
    fflush(stdout);
  }
  if (perk_until) wake = fmin(wake, perk_until);
  if (moving) wake = fmin(wake, still_at);

  if (!surface) snap();
  if (configured && !stalled(t) && !starved) {
    advance(t);
    if (worth_drawing(0) ? t - last_draw >= pace()->gap - soon || dirty : dirty) draw(t);
    double next = t + next_update(t);
    if (blink_at > 0) next = fmin(next, fmax(blink_at, t + refresh_ms));
    if (next < INFINITY && !starved) wake = fmin(wake, on_grid(next));
  }
  hear_cursor(t);  // often there by now
  if (!paused && surface && cursor_fd < 0) {
    double poll = on_grid(next_poll);
    // Cursor and frame go together when they are a refresh apart, unless
    // things move so fast that the frame cannot wait.
    if (poll < wake && wake - poll < refresh_ms * 1.1) next_poll = wake;
    else if (poll > wake && poll - wake < refresh_ms * 1.1 && wake - t > refresh_ms * 1.5) wake = poll;
    else wake = fmin(wake, poll);
  }
  if (cursor_fd >= 0) wake = fmin(wake, cursor_asked + REPLY_LATE_MS + 1);
  return wake;
}

#ifndef OMIWINK_TEST
int main(void) {
  const char *run = getenv("XDG_RUNTIME_DIR"), *sig = getenv("HYPRLAND_INSTANCE_SIGNATURE");
  if (!run || !sig || snprintf(hypr.sun_path, sizeof hypr.sun_path, "%s/hypr/%s/.socket.sock", run, sig) >= (int)sizeof hypr.sun_path)
    die("Hyprland is not running");
  signal(SIGPIPE, SIG_DFL);
  prctl(PR_SET_TIMERSLACK, 1000000L);  // 1 ms, so the kernel can join our timers with others
  if (!(display = wl_display_connect(NULL))) die("no Wayland display");
  struct wl_registry *registry = wl_display_get_registry(display);
  wl_registry_add_listener(registry, &registry_events, NULL);
  if (wl_display_roundtrip(display) < 0 || wl_display_roundtrip(display) < 0) die("Wayland roundtrip failed");
  if (!compositor || !shm || !layer_shell || !viewporter || !scale_manager) die("missing Wayland protocols");
  fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK);
  say("ready 2");

  clock_ms = grid = now_ms();
  for (;;) {
    double t = now_ms(), wake = tick(t);
    // Buffer releases and frame callbacks wait for the next wakeup when that
    // is near. After the last frame, a single one collects them all.
    bool blocked = surface && (!configured || starved || stalled(t));
    bool listen = blocked || wake - t > DEAF_MS;
    if (listen && !blocked && t - last_draw < SETTLE_MS) { listen = false; wake = fmin(wake, last_draw + SETTLE_MS); }
    if (frame && !stalled(t)) wake = fmin(wake, frame_asked + FRAME_LATE_MS + 1);
    if (wl_display_flush(display) < 0 && errno != EAGAIN) die("Wayland connection lost");

    struct pollfd fds[3] = { { STDIN_FILENO, POLLIN, 0 }, { wl_display_get_fd(display), listen ? POLLIN : 0, 0 },
                             { cursor_fd, wake - t > REPLY_MS ? POLLIN : 0, 0 } };
    double wait = fmax(0, wake - now_ms());
    struct timespec limit = { (time_t)(fmin(wait, 1e6) / 1e3), (long)(fmod(fmin(wait, 1e6), 1e3) * 1e6) };
    ppoll(fds, 3, isinf(wake) ? NULL : &limit, NULL);
    // Between frames there is only something to hear when a buffer or the
    // frame callback is needed back.
    if (fds[1].revents || frame || no_buffer()) read_wayland();
    if (!fds[0].revents) continue;
    ssize_t n = read(STDIN_FILENO, in + in_len, sizeof in - in_len);
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) return 0;
    if (n > 0) in_len += n;
    run_lines(now_ms());
  }
}
#endif
