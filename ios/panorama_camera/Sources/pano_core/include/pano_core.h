/* pano_core: stitches a horizontal camera sweep into one upright YUV image, strip by strip.
 * Plain C, no dependencies, not thread-safe: one session = one thread at a time. */
#ifndef PANO_CORE_H
#define PANO_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PanoSession PanoSession;

typedef enum {
  PANO_OK = 0,          /* appended (also returned for the first usable frame) */
  PANO_IDLE = 1,        /* not appended: shift < min_shift, direction not locked yet, or < frame_h/32 backwards */
  PANO_TOO_FAST = 2,    /* appended, moved > frame_h/8 since the previous frame */
  PANO_LOW_TEXTURE = 3, /* not appended */
  PANO_REVERSED = 4,    /* not appended: >= frame_h/32 against the locked direction */
  PANO_DRIFT = 5,       /* appended, vertical drift was clamped at frame_w/8 (wins over TOO_FAST) */
  PANO_FULL = 6         /* not appended: max_len reached, or pano_finish already called */
} PanoStatus;

typedef struct {
  int max_len;       /* output capacity along the sweep, upright pixels; >= frame_h, rounded down to even */
  int feather;       /* linear blend width at each seam; 0..frame_h/8, rounded down to even */
  int min_shift;     /* smaller shifts count as standing still; >= 1 */
  float min_texture; /* mean |difference| of neighbouring row averages, in grey levels */
  float tie_ratio;   /* shifts scoring <= tie_ratio * best are ties, the one nearest the last shift wins; >= 1 */
} PanoConfig;

/* Upright image. Only [x0,x1) x [y0,y1) is valid, all four are even.
 * y and uv point at pixel (0,0); both planes use `stride` bytes per row, uv has height/2 rows
 * and keeps the byte order (NV12/NV21) of the input. Owned by the session. */
typedef struct {
  const uint8_t *y;
  const uint8_t *uv;
  int stride;
  int height;
  int x0, y0, x1, y1;
} PanoImage;

typedef struct {
  int frames;      /* pano_add_frame calls */
  int accepted;    /* frames taken into the image */
  int last_shift;  /* last measured shift; > 0: camera moved right */
  int last_cross;  /* last measured vertical shift; > 0: camera moved down */
  int band_spread; /* max - min shift of the 3 bands for the last measured shift */
  int length;      /* current valid width, x1 - x0 */
} PanoStats;

PanoConfig pano_default_config(void);

/* frame_w x frame_h is the camera buffer size. rotation = clockwise degrees that turn the buffer upright:
 * 90 or 270 with a phone in portrait, 0 or 180 in landscape.
 * Below and above, "frame_h" is the width of the upright frame and "frame_w" its height, as in portrait;
 * in landscape swap the two.
 * cfg == NULL means defaults.
 * Returns NULL unless frame_w and frame_h are even and >= 64, rotation is one of the four and cfg is in
 * the ranges above; also NULL when out of memory. */
PanoSession *pano_create(int frame_w, int frame_h, int rotation, const PanoConfig *cfg);

/* Buffers are only read during the call. Strides must be >= frame_w. Bytes read, at most:
 *   y : y_stride * (frame_h - 1) + frame_w
 *   uv: uv_stride * (frame_h / 2 - 1) + frame_w - 1
 * (Android's interleaved chroma buffer is one byte short of a full last row, so the very last
 * chroma byte is never read.)
 *
 * The sweep direction locks once the camera is frame_h/12 away from the first frame; until then frames
 * are PANO_IDLE and the movement accumulates. Left to right grows from x = 0; right to left grows
 * down from x = max_len, so the valid area moves there, once, when that direction locks.
 * Shifts beyond frame_h/4 between accepted frames cannot be measured. */
PanoStatus pano_add_frame(PanoSession *s, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride);

/* Appends the trailing half of the last accepted frame. Later frames return PANO_FULL. */
void pano_finish(PanoSession *s);

PanoImage pano_image(const PanoSession *s);
/* The image shrunk `scale` times (even, >= 2) for a preview: every pixel is the average of a
 * scale x scale block, so edges stay smooth. Writes columns [from,to) of the small image as RGBA, height / scale
 * rows of (to - from) * 4 bytes. cr_first: 1 when the input was NV21, 0 for NV12.
 * Needs 0 <= from <= to and to * scale <= stride. */
void pano_shrink(const PanoSession *s, int scale, int from, int to, int cr_first, uint8_t *rgba);

PanoStats pano_stats(const PanoSession *s);
void pano_destroy(PanoSession *s);

#ifdef __cplusplus
}
#endif

#endif