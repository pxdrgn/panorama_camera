/* Synthetic sweeps over a noise scene. Build and run:
 *   CORE=ios/panorama_camera/Sources/pano_core
 *   cc -std=c11 -O2 -Wall -Wextra -fsanitize=address,undefined -I $CORE/include -o /tmp/pano_test \
 *      $CORE/pano_core.c test/native/pano_core_test.c -lm && /tmp/pano_test
 * Add --bench (built without sanitizers) to time 1920x1080 frames. */
#include "pano_core.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { FW = 640, FH = 480, Y_OFF = 30, LOCK = FH / 12 };

typedef struct {
  int w, h;
  uint8_t *y, *uv; /* uv interleaved, w bytes per row */
} Scene;

typedef struct {
  uint8_t *y, *uv;
} Frame;

static const int STEPS[] = {6, 14, 22, 30, 38};
#define N_STEPS ((int)(sizeof STEPS / sizeof STEPS[0]))

/* 96..159. Two unrelated spots differ by ~21 on average and a one pixel misalignment costs ~5,
 * so the "< 3" limits below catch both. */
static uint8_t noise(uint32_t x, uint32_t y, uint32_t seed) {
  uint32_t h = x * 374761393u + y * 668265263u + seed * 2246822519u;
  h = (h ^ (h >> 13)) * 1274126177u;
  h = (h ^ (h >> 16)) * 2654435761u;
  return (uint8_t)(96 + (h >> 26));
}

static Scene make_periodic_scene(int w, int h, int period) {
  Scene sc = {w, h, malloc((size_t)w * h), malloc((size_t)w * h / 2)};
  assert(sc.y && sc.uv);
  for (int y = 0; y < h; y++)
    for (int x = 0; x < w; x++) sc.y[(size_t)y * w + x] = noise(x % period / 4, y / 4, 1);
  for (int y = 0; y < h / 2; y++)
    for (int x = 0; x < w; x++) sc.uv[(size_t)y * w + x] = noise((x & ~1) % period / 4, y / 2, 2 + (x & 1));
  return sc;
}

static Scene make_scene(int w, int h, uint32_t seed) {
  Scene sc = make_periodic_scene(w, h, w);
  for (int y = 0; y < h; y++)
    for (int x = 0; x < w; x++) sc.y[(size_t)y * w + x] = noise(x / 4, y / 4, seed);
  return sc;
}

static void free_scene(Scene *sc) {
  free(sc->y);
  free(sc->uv);
}

/* Cuts an upright window (fh wide, fw high) and turns it back into a sensor buffer. Buffers have
 * exactly the documented size, so ASan reports any read past them; padding is 0xFF. */
static Frame grab_frame(const Scene *sc, int x, int y_off, int rotation, int fw, int fh, int stride) {
  size_t y_size = (size_t)stride * (fh - 1) + fw;
  size_t uv_size = (size_t)stride * (fh / 2 - 1) + fw - 1;
  Frame f = {malloc(y_size), malloc(uv_size)};
  assert(f.y && f.uv);
  int upright_w = rotation % 180 ? fh : fw, upright_h = rotation % 180 ? fw : fh;
  assert(x >= 0 && x + upright_w <= sc->w && y_off >= 0 && y_off + upright_h <= sc->h);
  memset(f.y, 0xFF, y_size);
  memset(f.uv, 0xFF, uv_size);
  for (int r = 0; r < fh; r++)
    for (int c = 0; c < fw; c++) {
      int u = rotation == 90 ? fh - 1 - r : rotation == 270 ? r : rotation ? fw - 1 - c : c;
      int v = rotation == 90 ? c : rotation == 270 ? fw - 1 - c : rotation ? fh - 1 - r : r;
      f.y[(size_t)r * stride + c] = sc->y[(size_t)(y_off + v) * sc->w + x + u];
    }
  for (int r = 0; r < fh / 2; r++)
    for (int c = 0; c < fw / 2; c++) {
      int u = rotation == 90 ? fh / 2 - 1 - r : rotation == 270 ? r : rotation ? fw / 2 - 1 - c : c;
      int v = rotation == 90 ? c : rotation == 270 ? fw / 2 - 1 - c : rotation ? fh / 2 - 1 - r : r;
      const uint8_t *src = sc->uv + (size_t)(y_off / 2 + v) * sc->w + (x / 2 + u) * 2;
      size_t at = (size_t)r * stride + c * 2;
      f.uv[at] = src[0];
      if (at + 1 < uv_size) f.uv[at + 1] = src[1];
    }
  return f;
}

static PanoStatus feed(PanoSession *s, const Scene *sc, int x, int y_off, int rotation, int stride) {
  Frame f = grab_frame(sc, x, y_off, rotation, FW, FH, stride);
  PanoStatus st = pano_add_frame(s, f.y, stride, f.uv, stride);
  free(f.y);
  free(f.uv);
  return st;
}

/* Sweeps to the edge of the scene; returns the last x. Expects PANO_OK for the first frame, PANO_IDLE
 * until the sweep is LOCK px away from it (direction not locked yet), then `want`. */
static int sweep(PanoSession *s, const Scene *sc, int x, int dir, const int *steps, int n, int rotation,
                 int stride, PanoStatus want) {
  int first = x;
  for (int i = 0;; i++) {
    PanoStatus st = feed(s, sc, x, Y_OFF, rotation, stride);
    assert(st == (!i ? PANO_OK : abs(x - first) < LOCK ? PANO_IDLE : want));
    int next = x + dir * steps[i % n];
    if (next < 0 || next + FH > sc->w) return x;
    x = next;
  }
}

/* Scene column x_scene0 is expected at img.x0, scene row y_off0 at image row 0. */
static double mean_abs_diff(PanoImage img, const Scene *sc, int x_scene0, int y_off0) {
  double sum = 0;
  assert(img.x1 > img.x0 && img.y1 > img.y0);
  for (int y = img.y0; y < img.y1; y++)
    for (int x = img.x0; x < img.x1 && x - img.x0 + x_scene0 < sc->w; x++)
      sum += abs(img.y[(size_t)y * img.stride + x] - sc->y[(size_t)(y + y_off0) * sc->w + x - img.x0 + x_scene0]);
  return sum / ((double)(img.x1 - img.x0) * (img.y1 - img.y0));
}

static double mean_abs_diff_uv(PanoImage img, const Scene *sc, int x_scene0, int y_off0) {
  double sum = 0;
  for (int y = img.y0 / 2; y < img.y1 / 2; y++)
    for (int x = img.x0; x < img.x1 && x - img.x0 + x_scene0 < sc->w; x++)
      sum += abs(img.uv[(size_t)y * img.stride + x] - sc->uv[(size_t)(y + y_off0 / 2) * sc->w + x - img.x0 + x_scene0]);
  return sum / ((double)(img.x1 - img.x0) * ((img.y1 - img.y0) / 2));
}

static void check_image(PanoSession *s, const Scene *sc, int x_first, int x_last, double limit) {
  PanoImage img = pano_image(s);
  int left = x_first < x_last ? x_first : x_last;
  assert(abs((img.x1 - img.x0) - (abs(x_last - x_first) + FH)) <= 4);
  assert(pano_stats(s).length == img.x1 - img.x0);
  assert(mean_abs_diff(img, sc, left, Y_OFF) < limit);
  assert(mean_abs_diff_uv(img, sc, left, Y_OFF) < limit);
}

static PanoSession *sweep_ltr(const Scene *sc, int rotation, int stride) {
  PanoSession *s = pano_create(FW, FH, rotation, NULL);
  assert(s);
  int last = sweep(s, sc, 0, 1, STEPS, N_STEPS, rotation, stride, PANO_OK);
  pano_finish(s);
  assert(pano_image(s).x0 == 0);
  check_image(s, sc, 0, last, 3.0);
  return s;
}

static void test_sweep_ltr(void) {
  Scene sc = make_scene(3000, 700, 7);
  pano_destroy(sweep_ltr(&sc, 90, FW));

  /* Odd steps: strips are even, so the leftover pixel must carry over instead of adding up. */
  int odd = 7;
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  int last = sweep(s, &sc, 0, 1, &odd, 1, 90, FW, PANO_OK);
  pano_finish(s);
  assert(abs(pano_stats(s).length - (last + FH)) <= 4);
  assert(mean_abs_diff(pano_image(s), &sc, 0, Y_OFF) < 4.0);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_sweep_rtl(void) {
  Scene sc = make_scene(3000, 700, 7);
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  int last = sweep(s, &sc, 2520, -1, STEPS, N_STEPS, 90, FW, PANO_OK);
  pano_finish(s);
  assert(pano_image(s).x1 == pano_default_config().max_len);
  check_image(s, &sc, 2520, last, 3.0);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_rotation_270(void) {
  Scene sc = make_scene(3000, 700, 7);
  pano_destroy(sweep_ltr(&sc, 270, FW));
  free_scene(&sc);
}

static void test_landscape(void) {
  Scene sc = make_scene(3000, 700, 7);
  for (int rotation = 0; rotation <= 180; rotation += 180)
    for (int dir = 1; dir >= -1; dir -= 2) {
      PanoSession *s = pano_create(FW, FH, rotation, NULL);
      int x = dir > 0 ? 0 : sc.w - FW, last = x;
      for (int i = 0; x >= 0 && x + FW <= sc.w; i++) {
        PanoStatus st = feed(s, &sc, x, Y_OFF + i % 2 * 4, rotation, FW + 13);
        assert(st == (i && abs(x - (dir > 0 ? 0 : sc.w - FW)) < FW / 12 ? PANO_IDLE : PANO_OK));
        if (st == PANO_OK && i) assert(pano_stats(s).last_shift * dir > 0);
        last = x;
        x += dir * STEPS[i % N_STEPS];
      }
      pano_finish(s);
      PanoImage img = pano_image(s);
      assert(img.height == FH);
      assert(abs((img.x1 - img.x0) - ((dir > 0 ? last : sc.w - FW - last) + FW)) <= 4);
      assert(mean_abs_diff(img, &sc, dir > 0 ? 0 : last, Y_OFF) < 4.0);
      assert(mean_abs_diff_uv(img, &sc, dir > 0 ? 0 : last, Y_OFF) < 4.0);
      pano_destroy(s);
    }
  free_scene(&sc);
}

static void test_cross_jitter(void) {
  Scene sc = make_scene(3000, 700, 7);
  for (int rotation = 90; rotation <= 270; rotation += 180) {
    PanoSession *s = pano_create(FW, FH, rotation, NULL);
    int x = 0, y_off = 20, dy = 3, last = 0, ref_y_off = 20;
    for (int i = 0; x + FH <= sc.w; i++) {
      PanoStatus st = feed(s, &sc, x, y_off, rotation, FW);
      assert(st == (x && x < LOCK ? PANO_IDLE : PANO_OK));
      if (st == PANO_OK) {
        assert(pano_stats(s).last_cross == y_off - ref_y_off);
        ref_y_off = y_off;
      }
      last = x;
      x += STEPS[i % N_STEPS];
      if (y_off + dy > 40 || y_off + dy < 20) dy = -dy;
      y_off += dy;
    }
    pano_finish(s);
    PanoImage img = pano_image(s);
    assert(abs((img.x1 - img.x0) - (last + FH)) <= 4);
    assert(mean_abs_diff(img, &sc, 0, 20) < 4.0);
    assert(img.y1 - img.y0 >= 600);
    pano_destroy(s);
  }
  free_scene(&sc);

  /* Drifting steadily past 1/8 of the height: clamped, reported, and cropped to what is valid. */
  sc = make_scene(1500, 900, 7);
  for (int dy = 4; dy >= -4; dy -= 8) {
    PanoSession *s = pano_create(FW, FH, 90, NULL);
    for (int i = 0; i <= 25; i++) {
      PanoStatus st = feed(s, &sc, i * 20, 120 + i * dy, 90, FW);
      assert(st == (i * 4 > FW / 8 ? PANO_DRIFT : i == 1 ? PANO_IDLE : PANO_OK));
    }
    PanoImage img = pano_image(s);
    assert(img.y0 == (dy > 0 ? FW / 8 : 0) && img.y1 == (dy > 0 ? FW : FW - FW / 8));
    pano_destroy(s);
  }
  free_scene(&sc);
}

static void test_periodic_shelf(void) {
  Scene sc = make_periodic_scene(3000, 700, 40);
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  int x = 0, step = 8, last = 0;
  while (x + FH <= sc.w) {
    assert(feed(s, &sc, x, Y_OFF, 90, FW) == (x && x < LOCK ? PANO_IDLE : PANO_OK));
    last = x;
    x += step;
    step = step < 24 ? step + 8 : 28;
  }
  pano_finish(s);
  assert(abs(pano_stats(s).length - (last + FH)) <= 4);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_flat_frames(void) {
  static uint8_t flat[FW * FH];
  memset(flat, 128, sizeof flat);
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  for (int i = 0; i < 10; i++) {
    assert(pano_add_frame(s, flat, FW, flat, FW) == PANO_LOW_TEXTURE);
    assert(pano_stats(s).length == 0);
  }
  /* The session starts at the first usable frame; flat frames after it change nothing. */
  Scene sc = make_scene(600, 700, 7);
  assert(feed(s, &sc, 0, Y_OFF, 90, FW) == PANO_OK);
  assert(pano_stats(s).length == FH / 2);
  assert(pano_add_frame(s, flat, FW, flat, FW) == PANO_LOW_TEXTURE);
  assert(pano_stats(s).length == FH / 2);
  assert(pano_stats(s).frames == 12 && pano_stats(s).accepted == 1);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_idle(void) {
  Scene sc = make_scene(600, 700, 7);
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  assert(feed(s, &sc, 0, Y_OFF, 90, FW) == PANO_OK);
  int length = pano_stats(s).length;
  for (int i = 0; i < 4; i++) {
    assert(feed(s, &sc, 0, Y_OFF, 90, FW) == PANO_IDLE);
    assert(pano_stats(s).length == length);
  }
  pano_finish(s);
  check_image(s, &sc, 0, 0, 0.001); /* a single frame comes out whole */
  pano_destroy(s);
  free_scene(&sc);
}

static void test_reversed(void) {
  Scene sc = make_scene(3000, 700, 7);
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  int x = 0;
  for (; x <= 200; x += 20) assert(feed(s, &sc, x, Y_OFF, 90, FW) == (x == 20 ? PANO_IDLE : PANO_OK));
  assert(feed(s, &sc, 186, Y_OFF, 90, FW) == PANO_IDLE); /* a small wobble is not a reversal */
  for (x = 180; x >= 140; x -= 20) assert(feed(s, &sc, x, Y_OFF, 90, FW) == PANO_REVERSED);
  for (x = 160; x + FH <= sc.w; x += 20) feed(s, &sc, x, Y_OFF, 90, FW);
  pano_finish(s);
  check_image(s, &sc, 0, x - 20, 3.0);
  pano_destroy(s);

  /* Hand shake to the left right after start must not lock out a left to right sweep, and nothing
   * measured from the first frame is lost. */
  static const int shake[] = {40, 10, 1, 45, 79};
  s = pano_create(FW, FH, 90, NULL);
  for (int i = 0; i < 5; i++) assert(feed(s, &sc, shake[i], Y_OFF, 90, FW) == (i ? PANO_IDLE : PANO_OK));
  for (x = 80; x + FH <= sc.w; x += 20) assert(feed(s, &sc, x, Y_OFF, 90, FW) == PANO_OK);
  pano_finish(s);
  assert(pano_image(s).x0 == 0);
  check_image(s, &sc, 40, x - 20, 3.0);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_frame_gap(void) {
  Scene sc = make_scene(3000, 700, 7);
  int step = 100;
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  int last = sweep(s, &sc, 0, 1, &step, 1, 90, FW, PANO_TOO_FAST);
  pano_finish(s);
  check_image(s, &sc, 0, last, 3.0);
  pano_destroy(s);

  /* The move that locks is the sum of several frames, which is not too fast. */
  step = 35;
  s = pano_create(FW, FH, 90, NULL);
  sweep(s, &sc, 0, 1, &step, 1, 90, FW, PANO_OK);
  pano_destroy(s);
  free_scene(&sc);
}

static void test_full(void) {
  Scene sc = make_scene(3000, 700, 7);
  PanoConfig cfg = pano_default_config();
  cfg.max_len = 1000;
  for (int dir = 1; dir >= -1; dir -= 2) {
    PanoSession *s = pano_create(FW, FH, 90, &cfg);
    int full = 0;
    for (int i = 0; i <= 80; i++) {
      PanoStatus st = feed(s, &sc, dir > 0 ? i * 30 : 2520 - i * 30, Y_OFF, 90, FW);
      if (full) assert(st == PANO_FULL);
      full |= st == PANO_FULL;
    }
    assert(full);
    pano_finish(s);
    PanoImage img = pano_image(s);
    assert(img.x0 >= 0 && img.x1 <= 1000);
    assert(img.x1 - img.x0 > 1000 - 30);
    assert(mean_abs_diff(img, &sc, dir > 0 ? 0 : 3000 - (img.x1 - img.x0), Y_OFF) < 3.0);
    pano_destroy(s);
  }
  free_scene(&sc);
}

static void test_padded_stride(void) {
  Scene sc = make_scene(3000, 700, 7);
  PanoSession *a = sweep_ltr(&sc, 90, FW), *b = sweep_ltr(&sc, 90, FW + 13);
  PanoImage p = pano_image(a), q = pano_image(b);
  assert(p.x0 == q.x0 && p.x1 == q.x1 && p.y0 == q.y0 && p.y1 == q.y1);
  for (int y = p.y0; y < p.y1; y++)
    assert(!memcmp(p.y + (size_t)y * p.stride + p.x0, q.y + (size_t)y * q.stride + q.x0, p.x1 - p.x0));
  for (int y = p.y0 / 2; y < p.y1 / 2; y++)
    assert(!memcmp(p.uv + (size_t)y * p.stride + p.x0, q.uv + (size_t)y * q.stride + q.x0, p.x1 - p.x0));
  pano_destroy(a);
  pano_destroy(b);
  free_scene(&sc);
}

static void test_shrink(void) {
  /* One pixel wide black and white lines: picking single pixels would give all black or all white. */
  static uint8_t y[FW * FH], uv[FW * FH / 2];
  for (int r = 0; r < FH; r++) memset(y + r * FW, r & 1 ? 255 : 0, FW);
  for (int i = 0; i < FW * FH / 2; i++) uv[i] = i & 1 ? 128 : 178; /* first chroma byte is raised */
  PanoSession *s = pano_create(FW, FH, 90, NULL);
  assert(pano_add_frame(s, y, FW, uv, FW) == PANO_OK);
  enum { SCALE = 8, FROM = 3, TO = FH / 2 / SCALE, SIZE = (TO - FROM) * (FW / SCALE) * 4 };
  uint8_t *rgba = malloc(SIZE); /* exact, so ASan reports a write past it */
  for (int cr_first = 0; cr_first < 2; cr_first++) {
    pano_shrink(s, SCALE, FROM, TO, cr_first, rgba);
    for (int i = 0; i < SIZE; i += 4) {
      assert(rgba[i] == (cr_first ? 198 : 128) && rgba[i + 2] == (cr_first ? 128 : 216));
      assert(rgba[i + 1] < 128 && rgba[i + 3] == 255);
    }
  }
  free(rgba);
  pano_destroy(s);
}

static void test_bad_args(void) {
  assert(!pano_create(640, 480, 45, NULL));
  assert(!pano_create(0, 480, 90, NULL));
  assert(!pano_create(641, 480, 90, NULL));
  assert(!pano_create(640, 62, 90, NULL));
  PanoConfig cfg = pano_default_config();
  cfg.max_len = 479;
  assert(!pano_create(640, 480, 90, &cfg));
  pano_destroy(NULL);
}

static void bench(int rotation) {
  enum { W = 1920, H = 1080, N = 300, STEP = 20 };
  int along = rotation ? H : W;
  Scene sc = make_scene(along + N * STEP, W + 40, 7);
  PanoSession *s = pano_create(W, H, rotation, NULL);
  clock_t total = 0;
  for (int i = 0; i < N; i++) {
    Frame f = grab_frame(&sc, i * STEP, 20, rotation, W, H, W);
    clock_t t = clock();
    PanoStatus st = pano_add_frame(s, f.y, W, f.uv, W);
    total += clock() - t;
    assert(st == (i && i * STEP < along / 12 ? PANO_IDLE : PANO_OK));
    free(f.y);
    free(f.uv);
  }
  clock_t t = clock();
  pano_finish(s);
  printf("bench %dx%d rotation %d: %.3f ms/frame over %d frames, finish %.3f ms\n", W, H, rotation,
         total * 1000.0 / CLOCKS_PER_SEC / N, N, (clock() - t) * 1000.0 / CLOCKS_PER_SEC);
  pano_destroy(s);
  free_scene(&sc);
}

#define RUN(test) (test(), puts("ok " #test))

int main(int argc, char **argv) {
  RUN(test_sweep_ltr);
  RUN(test_sweep_rtl);
  RUN(test_rotation_270);
  RUN(test_landscape);
  RUN(test_cross_jitter);
  RUN(test_periodic_shelf);
  RUN(test_flat_frames);
  RUN(test_idle);
  RUN(test_reversed);
  RUN(test_frame_gap);
  RUN(test_full);
  RUN(test_padded_stride);
  RUN(test_shrink);
  RUN(test_bad_args);
  if (argc > 1 && !strcmp(argv[1], "--bench")) bench(90), bench(0);
  return 0;
}