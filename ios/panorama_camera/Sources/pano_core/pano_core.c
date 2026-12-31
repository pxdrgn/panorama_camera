#include "pano_core.h"

#include <stdlib.h>
#include <string.h>

/* Coordinates. The sensor buffer has rows r (0..h-1) and columns c (0..w-1); the upright frame has
 * columns u (0..h-1) and rows v (0..w-1). Rotations 0 and 180 are turned into 90 first.
 *   rotation  90: u = h-1-r, v = c        rotation 270: u = r, v = w-1-c
 * A sideways sweep therefore moves the content along sensor ROWS, which is why the shift is
 * searched on row sums. Upright pixel (u,v) of the last accepted frame lands on canvas pixel
 * (pos + u, drift + v); pos and drift are always even so chroma lines up. */

enum { BANDS = 3, CROSS_ROW_STEP = 8 };

/* Fractions of the upright frame width. The view is about 50 degrees wide, so 1/12 is 4 degrees.
 * Larger = more sensitive. LOCK: a frame may add 1/8 before TOO_FAST, and both must fit in `range`. */
enum { LOCK_DIVISOR = 12, REVERSE_DIVISOR = 32 };

struct PanoSession {
  int w, h; /* of the buffer the core works on, which is turned when `turned` is set */
  int turned, flip; /* the camera buffer is upright (rotation 0), or upside down (180: flip) */
  uint8_t *turned_y, *turned_uv;
  int up; /* +1 for rotation 90, -1 for 270: upright shift = up * row shift */
  PanoConfig cfg;
  int range, cross_range; /* largest shift searched, along and across the sweep */

  uint8_t *img_y, *img_uv;   /* canvas, max_len x w */
  uint8_t *last_y, *last_uv; /* last accepted frame, packed: the reference frame */

  int16_t *profiles;                 /* backing store of ref and cur */
  int16_t *ref[BANDS], *cur[BANDS];  /* h-1 row differences per band */
  uint32_t *col_sum;                 /* 2 x w */
  int16_t *col_diff;                 /* 2 x w */
  float *scores;

  int started, full;
  int dir;       /* +1 left to right, -1 right to left, 0 not locked yet */
  int prev_move;  /* where the next row shift is expected */
  int start_move; /* before the lock: last measured row shift from the first frame */
  int pos, drift;
  int carry, cross_carry; /* odd pixel left over from rounding down to even */
  int x0, y0, x1, y1;
  PanoStats stats;
};

PanoConfig pano_default_config(void) {
  /* min_texture: at 1080p a blank wall with sensor noise (sd 3) measures ~0.16, a faint noise scene ~0.4. */
  PanoConfig cfg = {.max_len = 8000, .feather = 8, .min_shift = 2, .min_texture = 0.25f, .tie_ratio = 1.1f};
  return cfg;
}

PanoSession *pano_create(int frame_w, int frame_h, int rotation, const PanoConfig *cfg) {
  PanoConfig c = cfg ? *cfg : pano_default_config();
  if (frame_w < 64 || frame_h < 64 || frame_w % 2 || frame_h % 2) return NULL;
  if (rotation != 0 && rotation != 90 && rotation != 180 && rotation != 270) return NULL;
  int turned = rotation % 180 == 0;
  if (turned) {
    int t = frame_w;
    frame_w = frame_h;
    frame_h = t;
  }
  if (c.max_len < frame_h || c.feather < 0 || c.feather > frame_h / 8 || c.min_shift < 1 ||
      !(c.min_texture >= 0) || !(c.tie_ratio >= 1))
    return NULL;
  c.max_len &= ~1;
  c.feather &= ~1;

  PanoSession *s = calloc(1, sizeof *s);
  if (!s) return NULL;
  size_t w = (size_t)frame_w, h = (size_t)frame_h, len = (size_t)c.max_len;
  s->w = frame_w;
  s->h = frame_h;
  s->turned = turned;
  s->flip = rotation == 180;
  s->up = rotation == 270 ? -1 : 1; /* turn_plane makes a rotation 90 buffer */
  s->cfg = c;
  /* A strip (range + a carried pixel) plus its feather fits in half a frame.
   * ponytail: shifts beyond a quarter frame are not detected, they match somewhere wrong; TOO_FAST
   * warns from 1/8 on. Report the match score if real sweeps get there. */
  s->range = frame_h / 4;
  s->cross_range = frame_w / 16;
  int max_range = s->range > s->cross_range ? s->range : s->cross_range;

  s->img_y = calloc(len, w);
  s->img_uv = calloc(len, w / 2);
  s->last_y = malloc(w * h);
  s->last_uv = malloc(w * h / 2);
  s->profiles = malloc(2 * BANDS * h * sizeof *s->profiles);
  s->col_sum = malloc(2 * w * sizeof *s->col_sum);
  s->col_diff = malloc(2 * w * sizeof *s->col_diff);
  s->scores = malloc((2 * (size_t)max_range + 1) * sizeof *s->scores);
  if (turned) {
    s->turned_y = malloc(w * h);
    s->turned_uv = malloc(w * h / 2);
  }
  if (!s->img_y || !s->img_uv || !s->last_y || !s->last_uv || !s->profiles || !s->col_sum ||
      !s->col_diff || !s->scores || (turned && (!s->turned_y || !s->turned_uv))) {
    pano_destroy(s);
    return NULL;
  }
  for (int b = 0; b < BANDS; b++) {
    s->ref[b] = s->profiles + b * h;
    s->cur[b] = s->profiles + (BANDS + b) * h;
  }
  return s;
}

void pano_destroy(PanoSession *s) {
  if (!s) return;
  free(s->img_y);
  free(s->img_uv);
  free(s->last_y);
  free(s->last_uv);
  free(s->profiles);
  free(s->col_sum);
  free(s->col_diff);
  free(s->scores);
  free(s->turned_y);
  free(s->turned_uv);
  free(s);
}

/* ---- Turning ---- */

/* Turns w x h pixels of bpp bytes by a quarter, into w packed rows of h pixels, so that rows run across
 * the sweep. In blocks, else every write misses the cache. */
static void turn_plane(const uint8_t *src, int stride, int w, int h, int bpp, int flip, uint8_t *dst) {
  enum { BLOCK = 32 };
  for (int c0 = 0; c0 < w; c0 += BLOCK)
    for (int r0 = 0; r0 < h; r0 += BLOCK)
      for (int c = c0; c < w && c < c0 + BLOCK; c++) {
        uint8_t *row = dst + (size_t)(flip ? c : w - 1 - c) * h * bpp;
        for (int r = r0; r < h && r < r0 + BLOCK; r++) {
          const uint8_t *in = src + (size_t)r * stride + (size_t)c * bpp;
          uint8_t *out = row + (size_t)(flip ? h - 1 - r : r) * bpp;
          out[0] = in[0];
          /* The very last chroma byte may not exist, see pano_core.h. */
          if (bpp == 2) out[1] = c == w - 1 && r == h - 1 ? in[-1] : in[1];
        }
      }
}

/* ---- Motion ---- */

/* Differences of neighbouring averages, in 1/64 grey level: any difference of two still fits int16. */
static void sums_to_diffs(const uint32_t *sum, int n, uint32_t count, int16_t *out) {
  int prev = (int)(sum[0] * 64 / count);
  for (int i = 1; i < n; i++) {
    int v = (int)(sum[i] * 64 / count);
    out[i - 1] = (int16_t)(v - prev);
    prev = v;
  }
}

static void row_profiles(PanoSession *s, const uint8_t *y, int stride) {
  int prev[BANDS] = {0};
  for (int r = 0; r < s->h; r++) {
    const uint8_t *row = y + (size_t)r * stride;
    for (int b = 0; b < BANDS; b++) {
      int from = s->w * b / BANDS, to = s->w * (b + 1) / BANDS;
      uint32_t sum = 0;
      for (int c = from; c < to; c += 2) sum += row[c];
      int v = (int)(sum * 64 / (uint32_t)((to - from + 1) / 2));
      if (r) s->cur[b][r - 1] = (int16_t)(v - prev[b]);
      prev[b] = v;
    }
  }
}

static float texture(const int16_t *diff, int n) {
  uint32_t sum = 0;
  for (int i = 0; i < n; i++) sum += (uint32_t)abs(diff[i]);
  return (float)sum / (64.0f * (float)n);
}

/* Finds m in [-range, range] such that b[i + m] matches a[i]. Among the near-best shifts (repeated
 * products give several) takes the one nearest `prior`. Only local minima count: the neighbours of
 * the best shift are often within tie_ratio too and would bias every shift towards the prior. */
static int best_shift(PanoSession *s, const int16_t *a, const int16_t *b, int n, int range, int prior) {
  float *score = s->scores + range;
  float best = 0;
  for (int m = -range; m <= range; m++) {
    const int16_t *pa = m < 0 ? a - m : a, *pb = m > 0 ? b + m : b;
    int count = n - abs(m);
    uint32_t sum = 0;
    for (int i = 0; i < count; i++) sum += (uint32_t)abs(pa[i] - pb[i]);
    score[m] = (float)sum / (float)count;
    if (m == -range || score[m] < best) best = score[m];
  }
  int found = 0, found_dist = -1;
  for (int m = -range; m <= range; m++) {
    if (score[m] > best * s->cfg.tie_ratio) continue;
    if (m > -range && score[m - 1] < score[m]) continue;
    if (m < range && score[m + 1] < score[m]) continue;
    int dist = abs(m - prior);
    if (found_dist < 0 || dist < found_dist || (dist == found_dist && score[m] < score[found])) {
      found = m;
      found_dist = dist;
    }
  }
  return found;
}

/* Column shift between the reference and y, using only rows that show the same content once the
 * row shift `move` is applied. */
static int cross_shift(PanoSession *s, const uint8_t *y, int stride, int move) {
  int w = s->w;
  uint32_t *sum_ref = s->col_sum, *sum_cur = s->col_sum + w, rows = 0;
  memset(s->col_sum, 0, 2 * (size_t)w * sizeof *s->col_sum);
  for (int r = 0; r < s->h; r += CROSS_ROW_STEP) {
    if (r + move < 0 || r + move >= s->h) continue;
    const uint8_t *a = s->last_y + (size_t)r * w;
    const uint8_t *b = y + (size_t)(r + move) * stride;
    for (int c = 0; c < w; c++) sum_ref[c] += a[c];
    for (int c = 0; c < w; c++) sum_cur[c] += b[c];
    rows++;
  }
  sums_to_diffs(sum_ref, w, rows, s->col_diff);
  sums_to_diffs(sum_cur, w, rows, s->col_diff + w);
  return best_shift(s, s->col_diff, s->col_diff + w, w - 1, s->cross_range, 0);
}

/* ---- Canvas ---- */

/* Writes upright columns [u0,u1) of the last accepted frame to the canvas. The first (fade_dir > 0)
 * or last (fade_dir < 0) `fade` columns blend into what is already there. */
static void put_columns(PanoSession *s, int u0, int u1, int fade, int fade_dir) {
  int len = s->cfg.max_len;
  for (int plane = 0; plane < 2; plane++) {
    /* The chroma plane is the same picture at half size with 2 bytes per pixel. */
    int div = plane ? 2 : 1, bpp = plane ? 2 : 1;
    int rows = s->h / div, cols = s->w / div;
    int from = u0 / div, to = u1 / div, ramp = fade / div;
    int drift = s->drift / div, pos = s->pos / div;
    const uint8_t *src = plane ? s->last_uv : s->last_y;
    uint8_t *dst = plane ? s->img_uv : s->img_y;
    int src_step = s->up > 0 ? -s->w : s->w; /* one upright column to the right */
    int first_row = s->up > 0 ? rows - 1 - from : from;

    for (int v = drift < 0 ? -drift : 0; v < cols && v + drift < cols; v++) {
      int c = s->up > 0 ? v : cols - 1 - v;
      const uint8_t *first = src + (size_t)first_row * s->w + c * bpp;
      uint8_t *out = dst + (size_t)(v + drift) * len + (size_t)(pos + from) * bpp;
      for (int u = from; u < to; u++, out += bpp) {
        const uint8_t *in = first + (u - from) * src_step;
        int d = fade_dir > 0 ? u - from : to - 1 - u;
        for (int k = 0; k < bpp; k++)
          out[k] = d < ramp ? (uint8_t)((in[k] * (d + 1) + out[k] * (ramp - d) + (ramp + 1) / 2) / (ramp + 1))
                            : in[k];
      }
    }
  }
}

static void keep_frame(PanoSession *s, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride) {
  size_t w = (size_t)s->w;
  int rows = s->h / 2;
  for (int r = 0; r < s->h; r++) memcpy(s->last_y + r * w, y + (size_t)r * y_stride, w);
  for (int r = 0; r < rows; r++)
    memcpy(s->last_uv + r * w, uv + (size_t)r * uv_stride, r == rows - 1 ? w - 1 : w);
  s->last_uv[rows * w - 1] = s->last_uv[rows * w - 3]; /* never read, see pano_core.h */

  for (int b = 0; b < BANDS; b++) {
    int16_t *t = s->ref[b];
    s->ref[b] = s->cur[b];
    s->cur[b] = t;
  }
  s->stats.accepted++;
}

/* Seams sit on this upright column, the middle of the frame. */
static int centre(const PanoSession *s) { return s->h / 4 * 2; }

static void start_at(PanoSession *s, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride) {
  keep_frame(s, y, y_stride, uv, uv_stride);
  s->started = 1;
  s->dir = 0;
  s->pos = s->drift = s->carry = s->cross_carry = 0;
  s->x0 = s->y0 = 0;
  s->x1 = centre(s);
  s->y1 = s->w;
  put_columns(s, 0, centre(s), 0, 1);
}

static void lock_direction(PanoSession *s, int dir) {
  s->dir = dir;
  if (dir > 0) return;
  /* start_at assumed left to right: move the first frame to the right end, leading half = right half. */
  s->pos = s->cfg.max_len - s->h;
  s->x0 = s->pos + centre(s);
  s->x1 = s->cfg.max_len;
  put_columns(s, centre(s), s->h, 0, 1);
}

/* ---- API ---- */

static int median3(int a, int b, int c) {
  int lo = a < b ? a : b, hi = a < b ? b : a;
  return c < lo ? lo : c > hi ? hi : c;
}

PanoStatus pano_add_frame(PanoSession *s, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride) {
  s->stats.frames++;
  if (s->full) return PANO_FULL;

  if (s->turned) {
    turn_plane(y, y_stride, s->h, s->w, 1, s->flip, s->turned_y);
    turn_plane(uv, uv_stride, s->h / 2, s->w / 2, 2, s->flip, s->turned_uv);
    y = s->turned_y;
    uv = s->turned_uv;
    y_stride = uv_stride = s->w;
  }

  row_profiles(s, y, y_stride);
  if (texture(s->cur[BANDS / 2], s->h - 1) < s->cfg.min_texture) return PANO_LOW_TEXTURE;
  if (!s->started) {
    start_at(s, y, y_stride, uv, uv_stride);
    return PANO_OK;
  }

  int m[BANDS];
  for (int b = 0; b < BANDS; b++) m[b] = best_shift(s, s->ref[b], s->cur[b], s->h - 1, s->range, s->prev_move);
  int move = median3(m[0], m[1], m[2]);
  int lo = m[0], hi = m[0];
  for (int b = 1; b < BANDS; b++) {
    if (m[b] < lo) lo = m[b];
    if (m[b] > hi) hi = m[b];
  }
  int dir = s->up * move > 0 ? 1 : -1;
  int step = move; /* since the previous frame; `move` is since the last accepted one */
  s->stats.last_shift = s->up * move;
  s->stats.band_spread = hi - lo;

  if (!s->dir) {
    /* Hand shake must not lock the wrong way: keep the first frame as reference until the move is
     * clear. The prior runs ahead of the growing move, else on repeated products (period 40) a move
     * of 24 ties with -16 and the nearest to 0 would lock backwards. */
    step = move - s->start_move;
    s->start_move = move;
    s->prev_move = move + step;
    if (abs(move) < s->h / LOCK_DIVISOR) return PANO_IDLE;
  }
  if (abs(move) < s->cfg.min_shift) return PANO_IDLE;
  if (!s->dir) lock_direction(s, dir);
  if (dir != s->dir) return abs(move) < s->h / REVERSE_DIVISOR ? PANO_IDLE : PANO_REVERSED;

  int shift = abs(move) + s->carry;
  int width = shift & ~1;
  int pos = s->pos + dir * width;
  if (pos < 0 || pos + s->h > s->cfg.max_len) {
    s->full = 1;
    return PANO_FULL;
  }

  int cross = -s->up * cross_shift(s, y, y_stride, move);
  int drift = s->drift + cross + s->cross_carry;
  int limit = s->w / 16 * 2; /* 1/8 of the height, even */
  int clamped = abs(drift) > limit;
  if (clamped) drift = drift > 0 ? limit : -limit;
  s->cross_carry = drift & 1;
  s->drift = drift - s->cross_carry;
  s->stats.last_cross = cross;
  s->carry = shift - width;
  s->pos = pos;
  s->prev_move = step;
  if (s->drift > s->y0) s->y0 = s->drift;
  if (s->w + s->drift < s->y1) s->y1 = s->w + s->drift;

  keep_frame(s, y, y_stride, uv, uv_stride);
  int fade = s->cfg.feather, c = centre(s);
  if (dir > 0) {
    put_columns(s, c - width - fade, c, fade, 1);
    s->x1 = pos + c;
  } else {
    put_columns(s, c, c + width + fade, fade, -1);
    s->x0 = pos + c;
  }
  if (clamped) return PANO_DRIFT;
  return abs(step) > s->h / 8 ? PANO_TOO_FAST : PANO_OK;
}

void pano_finish(PanoSession *s) {
  s->full = 1;
  if (!s->started) return;
  if (s->dir < 0) {
    put_columns(s, 0, centre(s), 0, 1);
    s->x0 = s->pos;
  } else {
    put_columns(s, centre(s), s->h, 0, 1);
    s->x1 = s->pos + s->h;
  }
}

PanoImage pano_image(const PanoSession *s) {
  PanoImage img = {.y = s->img_y, .uv = s->img_uv, .stride = s->cfg.max_len, .height = s->w,
                   .x0 = s->x0, .y0 = s->y0, .x1 = s->x1, .y1 = s->y1};
  return img;
}

static uint8_t to_byte(float v) { return v <= 0 ? 0 : v >= 255 ? 255 : (uint8_t)(v + 0.5f); }

void pano_shrink(const PanoSession *s, int scale, int from, int to, int cr_first, uint8_t *rgba) {
  int half = scale / 2;
  size_t len = (size_t)s->cfg.max_len;
  float luma_div = 1.0f / (float)(scale * scale), chroma_div = 1.0f / (float)(half * half);
  for (int row = 0; row < s->w / scale; row++) {
    const uint8_t *y = s->img_y + (size_t)row * scale * len, *uv = s->img_uv + (size_t)row * half * len;
    for (int col = from; col < to; col++) {
      uint32_t sum = 0, sum0 = 0, sum1 = 0;
      for (int r = 0; r < scale; r++)
        for (int c = 0; c < scale; c++) sum += y[r * len + (size_t)(col * scale + c)];
      for (int r = 0; r < half; r++)
        for (int c = 0; c < scale; c += 2) {
          sum0 += uv[r * len + (size_t)(col * scale + c)];
          sum1 += uv[r * len + (size_t)(col * scale + c + 1)];
        }
      float luma = (float)sum * luma_div;
      float cr = (float)(cr_first ? sum0 : sum1) * chroma_div - 128, cb = (float)(cr_first ? sum1 : sum0) * chroma_div - 128;
      *rgba++ = to_byte(luma + 1.402f * cr);
      *rgba++ = to_byte(luma - 0.344f * cb - 0.714f * cr);
      *rgba++ = to_byte(luma + 1.772f * cb);
      *rgba++ = 255;
    }
  }
}

PanoStats pano_stats(const PanoSession *s) {
  PanoStats st = s->stats;
  st.length = s->x1 - s->x0;
  return st;
}