/* JNI side of dev.panorama_camera.PanoCore. The Kotlin class guards the handle and serialises the
 * calls; this file checks every buffer before the core reads it. */
#include <jni.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "pano_core.h"

#define PANO_FN(type, name) JNIEXPORT type JNICALL Java_dev_panorama_1camera_PanoCore_##name

typedef struct {
  PanoSession *core;
  int w, h;
  uint8_t *uv; /* interleaved chroma for nativeAddFramePlanar, w bytes per row */
} Bridge;

static Bridge *bridge(jlong handle) { return (Bridge *)(intptr_t)handle; }

/* Address of a camera plane, or NULL with an IllegalArgumentException pending. */
static uint8_t *plane(JNIEnv *env, jobject buffer, const char *name, int stride, int min_stride, int rows,
                      int last_row) {
  char msg[128];
  uint8_t *data = (*env)->GetDirectBufferAddress(env, buffer);
  if (!data) {
    snprintf(msg, sizeof msg, "%s is not a direct ByteBuffer", name);
  } else if (stride < min_stride) {
    snprintf(msg, sizeof msg, "%s stride %d < %d", name, stride, min_stride);
  } else {
    int64_t need = (int64_t)stride * (rows - 1) + last_row;
    int64_t have = (*env)->GetDirectBufferCapacity(env, buffer);
    if (have >= need) return data;
    snprintf(msg, sizeof msg, "%s has %lld bytes, needs %lld", name, (long long)have, (long long)need);
  }
  (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/IllegalArgumentException"), msg);
  return NULL;
}

/* 0 when the core rejects the arguments, the image would not fit a ByteBuffer, or out of memory. */
PANO_FN(jlong, nativeCreate)(JNIEnv *env, jobject self, jint w, jint h, jint rotation, jint max_len) {
  (void)env, (void)self;
  if ((int64_t)max_len * w > INT32_MAX) return 0;
  PanoConfig cfg = pano_default_config();
  cfg.max_len = max_len;
  PanoSession *core = pano_create(w, h, rotation, &cfg);
  if (!core) return 0;
  Bridge *b = malloc(sizeof *b);
  uint8_t *uv = malloc((size_t)w * h / 2);
  if (!b || !uv) {
    free(b);
    free(uv);
    pano_destroy(core);
    return 0;
  }
  *b = (Bridge){.core = core, .w = w, .h = h, .uv = uv};
  return (jlong)(intptr_t)b;
}

PANO_FN(jint, nativeAddFrame)(JNIEnv *env, jobject self, jlong handle, jobject y, jint y_stride, jobject uv,
                              jint uv_stride) {
  (void)self;
  Bridge *b = bridge(handle);
  const uint8_t *py = plane(env, y, "y", y_stride, b->w, b->h, b->w);
  if (!py) return -1;
  const uint8_t *puv = plane(env, uv, "uv", uv_stride, b->w, b->h / 2, b->w - 1);
  if (!puv) return -1;
  return pano_add_frame(b->core, py, y_stride, puv, uv_stride);
}

PANO_FN(jint, nativeAddFramePlanar)(JNIEnv *env, jobject self, jlong handle, jobject y, jint y_stride,
                                    jobject first, jobject second, jint uv_stride) {
  (void)self;
  Bridge *b = bridge(handle);
  int cols = b->w / 2, rows = b->h / 2;
  const uint8_t *py = plane(env, y, "y", y_stride, b->w, b->h, b->w);
  if (!py) return -1;
  const uint8_t *p1 = plane(env, first, "first", uv_stride, cols, rows, cols);
  if (!p1) return -1;
  const uint8_t *p2 = plane(env, second, "second", uv_stride, cols, rows, cols);
  if (!p2) return -1;
  uint8_t *out = b->uv;
  for (int r = 0; r < rows; r++, p1 += uv_stride, p2 += uv_stride) {
    for (int c = 0; c < cols; c++) {
      *out++ = p1[c];
      *out++ = p2[c];
    }
  }
  return pano_add_frame(b->core, py, y_stride, b->uv, b->w);
}

PANO_FN(void, nativeFinish)(JNIEnv *env, jobject self, jlong handle) {
  (void)env, (void)self;
  pano_finish(bridge(handle)->core);
}

/* A view of the core's own memory, not a copy. */
PANO_FN(jobject, nativeImagePlane)(JNIEnv *env, jobject self, jlong handle, jboolean chroma) {
  (void)self;
  PanoImage img = pano_image(bridge(handle)->core);
  jlong size = (jlong)img.stride * img.height;
  return chroma ? (*env)->NewDirectByteBuffer(env, (void *)img.uv, size / 2)
                : (*env)->NewDirectByteBuffer(env, (void *)img.y, size);
}

/* NULL with an exception pending when out of memory or the range is invalid. */
PANO_FN(jbyteArray, nativeShrink)(JNIEnv *env, jobject self, jlong handle, jint scale, jint from, jint to) {
  (void)self;
  const PanoSession *core = bridge(handle)->core;
  PanoImage img = pano_image(core);
  if (scale < 2 || scale % 2 || from < 0 || to < from || to > img.stride / scale) {
    (*env)->ThrowNew(env, (*env)->FindClass(env, "java/lang/IllegalArgumentException"), "invalid strip range");
    return NULL;
  }
  jbyteArray out = (*env)->NewByteArray(env, (to - from) * (img.height / scale) * 4);
  if (!out) return NULL;
  void *rgba = (*env)->GetPrimitiveArrayCritical(env, out, NULL);
  if (!rgba) return NULL;
  pano_shrink(core, scale, from, to, 1, rgba);
  (*env)->ReleasePrimitiveArrayCritical(env, out, rgba, 0);
  return out;
}

/* {stride, height, x0, y0, x1, y1} */
PANO_FN(jintArray, nativeImageInfo)(JNIEnv *env, jobject self, jlong handle) {
  (void)self;
  PanoImage img = pano_image(bridge(handle)->core);
  const jint v[] = {img.stride, img.height, img.x0, img.y0, img.x1, img.y1};
  jintArray out = (*env)->NewIntArray(env, 6);
  if (out) (*env)->SetIntArrayRegion(env, out, 0, 6, v);
  return out;
}

/* In the order of the PanoStats constructor. */
PANO_FN(jintArray, nativeStats)(JNIEnv *env, jobject self, jlong handle) {
  (void)self;
  PanoStats st = pano_stats(bridge(handle)->core);
  const jint v[] = {st.frames, st.accepted, st.last_shift, st.last_cross, st.band_spread, st.length};
  jintArray out = (*env)->NewIntArray(env, 6);
  if (out) (*env)->SetIntArrayRegion(env, out, 0, 6, v);
  return out;
}

PANO_FN(void, nativeDestroy)(JNIEnv *env, jobject self, jlong handle) {
  (void)env, (void)self;
  Bridge *b = bridge(handle);
  pano_destroy(b->core);
  free(b->uv);
  free(b);
}