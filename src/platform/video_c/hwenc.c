// Escolhe o encoder da placa (hwenc.h): NVENC primeiro; se não abrir, no
// Windows o Media Foundation da placa que tiver (Intel Quick Sync, AMD...) e
// no Linux o VA-API (Intel/AMD). Quais tentar vem de quem chama (o Zig decide
// a ordem e pula o VA-API do driver da NVIDIA, que só decodifica).
#include "hwenc.h"
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct nvenc nvenc;
nvenc *nvenc_open(int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);
int nvenc_encode(nvenc *e, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
int nvenc_encode_dev(nvenc *e, uint64_t dev, int pitch, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
void nvenc_set_bitrate(nvenc *e, int bitrate);
void nvenc_set_fps(nvenc *e, int fps);
const char *nvenc_name(nvenc *e);
void nvenc_close(nvenc *e);

#ifdef _WIN32
typedef struct mfenc mfenc;
mfenc *mfenc_open(int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);
int mfenc_encode(mfenc *e, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
void mfenc_set_bitrate(mfenc *e, int bitrate);
const char *mfenc_name(mfenc *e);
void mfenc_close(mfenc *e);
int mfenc_encode_texture(mfenc *e, void *texture, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
int mfenc_takes_textures(mfenc *e);
void mfenc_set_d3d_device(void *dev);
#else
typedef struct vaenc vaenc;
vaenc *vaenc_open(int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);
int vaenc_encode(vaenc *e, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
int vaenc_encode_surface(vaenc *e, uint32_t surface, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
void vaenc_set_bitrate(vaenc *e, int bitrate);
const char *vaenc_name(vaenc *e);
void vaenc_close(vaenc *e);
#endif

void (*hwenc_log_fn)(const char *line) = NULL;

void hwenc_logf(const char *fmt, ...) {
    void (*fn)(const char *) = hwenc_log_fn;
    if (!fn) return;
    char b[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    fn(b);
}

struct hwenc {
    int kind;
    void *impl;
    // Media Foundation e VA-API não mudam o fps depois de abrir: a taxa por
    // quadro vale bitrate/fps de quando abriu. Com a tela mudando devagar (5
    // q/s num encoder aberto a 60) cada quadro ganhava 1/12 dos bits; a taxa
    // pedida a eles é corrigida pelo ritmo de verdade (hwenc_set_fps).
    int fps, real_fps, bitrate;
};

static int scaled_bitrate(const hwenc *h) {
    if (h->real_fps <= 0 || h->fps <= 0 || h->real_fps >= h->fps) return h->bitrate;
    const long long b = (long long)h->bitrate * h->fps / h->real_fps;
    const long long cap = (long long)h->bitrate * 4; // quem chama limita o fps a 1/4 do nominal
    return (int)(b < cap ? b : cap);
}

static volatile int g_effort = 1;

void hwenc_set_effort(int effort) {
    g_effort = effort < 0 ? 0 : effort > 2 ? 2 : effort;
}

int hwenc_effort(void) {
    return g_effort;
}

hwenc *hwenc_open(int which, int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen) {
    if (err && errlen > 0) err[0] = 0;
    if (width < 16 || height < 16 || (width & 1) || (height & 1)) {
        if (err && errlen > 0) snprintf(err, errlen, "tamanho inválido (%dx%d)", width, height);
        return NULL;
    }
    hwenc *h = calloc(1, sizeof *h);
    if (!h) return NULL;
    h->fps = fps;
    h->bitrate = bitrate;
    char nv_err[200] = "não tentado";
    if (which & HWENC_NVENC) {
        h->impl = nvenc_open(width, height, fps, bitrate, screen_mode, nv_err, sizeof nv_err);
        if (h->impl) {
            h->kind = HWENC_NVENC;
            return h;
        }
    }
#ifdef _WIN32
    if (which & HWENC_MF) {
        char mf_err[200] = "";
        h->impl = mfenc_open(width, height, fps, bitrate, screen_mode, mf_err, sizeof mf_err);
        if (h->impl) {
            h->kind = HWENC_MF;
            hwenc_logf("encoder: %s (Media Foundation; NVENC: %s)", mfenc_name(h->impl), nv_err);
            return h;
        }
        if (err && errlen > 0) snprintf(err, errlen, "NVENC: %s; Media Foundation: %s", nv_err, mf_err);
        free(h);
        return NULL;
    }
#else
    if (which & HWENC_VAAPI) {
        char va_err[200] = "";
        h->impl = vaenc_open(width, height, fps, bitrate, screen_mode, va_err, sizeof va_err);
        if (h->impl) {
            h->kind = HWENC_VAAPI;
            hwenc_logf("encoder: %s (NVENC: %s)", vaenc_name(h->impl), nv_err);
            return h;
        }
        if (err && errlen > 0) snprintf(err, errlen, "NVENC: %s; VA-API: %s", nv_err, va_err);
        free(h);
        return NULL;
    }
#endif
    if (err && errlen > 0) snprintf(err, errlen, "NVENC: %s", nv_err);
    free(h);
    return NULL;
}

int hwenc_kind(hwenc *h) {
    return h ? h->kind : 0;
}

int hwenc_encode(hwenc *h, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr) {
#ifdef _WIN32
    if (h->kind == HWENC_MF) return mfenc_encode(h->impl, pixels, stride, format, force_idr, out, out_len, is_idr);
#else
    if (h->kind == HWENC_VAAPI) return vaenc_encode(h->impl, pixels, stride, format, force_idr, out, out_len, is_idr);
#endif
    return nvenc_encode(h->impl, pixels, stride, format, force_idr, out, out_len, is_idr);
}

int hwenc_accepts_cuda(hwenc *h) {
    return h && h->kind == HWENC_NVENC;
}

int hwenc_is_va(hwenc *h) {
    return h && h->kind == HWENC_VAAPI;
}

int hwenc_encode_dev(hwenc *h, uint64_t dev, int pitch, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr) {
#ifdef _WIN32
    // Media Foundation: `dev` é a textura NV12 da captura (d3dvp_win.c)
    if (h->kind == HWENC_MF) return mfenc_encode_texture(h->impl, (void *)(uintptr_t)dev, force_idr, out, out_len, is_idr);
#else
    // VA-API: `dev` é a superfície NV12 do conversor (mesmo dispositivo)
    if (h->kind == HWENC_VAAPI) return vaenc_encode_surface(h->impl, (uint32_t)dev, force_idr, out, out_len, is_idr);
#endif
    if (h->kind != HWENC_NVENC) return -1;
    return nvenc_encode_dev(h->impl, dev, pitch, format, force_idr, out, out_len, is_idr);
}

void hwenc_set_bitrate(hwenc *h, int bitrate) {
    h->bitrate = bitrate;
#ifdef _WIN32
    if (h->kind == HWENC_MF) {
        mfenc_set_bitrate(h->impl, scaled_bitrate(h));
        return;
    }
#else
    if (h->kind == HWENC_VAAPI) {
        vaenc_set_bitrate(h->impl, scaled_bitrate(h));
        return;
    }
#endif
    nvenc_set_bitrate(h->impl, bitrate);
}

void hwenc_set_fps(hwenc *h, int fps) {
    if (h->kind == HWENC_NVENC) nvenc_set_fps(h->impl, fps);
    else {
        // VA-API e Media Foundation ficam no fps de quando abriram: corrige a taxa
        h->real_fps = fps;
        hwenc_set_bitrate(h, h->bitrate);
    }
}

const char *hwenc_name(hwenc *h) {
#ifdef _WIN32
    if (h->kind == HWENC_MF) return mfenc_name(h->impl);
#else
    if (h->kind == HWENC_VAAPI) return vaenc_name(h->impl);
#endif
    return nvenc_name(h->impl);
}

void hwenc_close(hwenc *h) {
    if (!h) return;
#ifdef _WIN32
    if (h->kind == HWENC_MF) mfenc_close(h->impl);
    else
#else
    if (h->kind == HWENC_VAAPI) vaenc_close(h->impl);
    else
#endif
        nvenc_close(h->impl);
    free(h);
}

int hwenc_accepts_d3d(hwenc *h) {
#ifdef _WIN32
    return h && h->kind == HWENC_MF && mfenc_takes_textures(h->impl);
#else
    (void)h;
    return 0;
#endif
}

hwenc *hwenc_open_d3d(void *d3d_dev, int which, int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen) {
#ifdef _WIN32
    // o dispositivo vale só pra esse encoder (a câmera, aberta em outra
    // thread, continua recebendo pela CPU)
    static SRWLOCK lock = SRWLOCK_INIT;
    AcquireSRWLockExclusive(&lock);
    mfenc_set_d3d_device(d3d_dev);
    hwenc *h = hwenc_open(which, width, height, fps, bitrate, screen_mode, err, errlen);
    mfenc_set_d3d_device(NULL);
    ReleaseSRWLockExclusive(&lock);
    return h;
#else
    (void)d3d_dev;
    return hwenc_open(which, width, height, fps, bitrate, screen_mode, err, errlen);
#endif
}

int hwenc_is_mf(hwenc *h) {
#ifdef _WIN32
    return h && h->kind == HWENC_MF;
#else
    (void)h;
    return 0;
#endif
}

// BT.601 de faixa limitada, a mesma conta da conversão para o I420 do resto
// do app (core/camera_formato.zig): Y por pixel, U/V pela média de cada 2x2.
void hwenc_to_nv12(const uint8_t *src, int stride, int w, int h, int format, uint8_t *y, int ys, uint8_t *uv, int uvs) {
    if (format == HWENC_I420) {
        const uint8_t *sy = src, *su = src + (size_t)w * h, *sv = su + (size_t)(w / 2) * (h / 2);
        for (int r = 0; r < h; r++) memcpy(y + (size_t)r * ys, sy + (size_t)r * w, (size_t)w);
        for (int r = 0; r < h / 2; r++) {
            uint8_t *d = uv + (size_t)r * uvs;
            const uint8_t *u = su + (size_t)r * (w / 2), *v = sv + (size_t)r * (w / 2);
            for (int x = 0; x < w / 2; x++) {
                d[2 * x] = u[x];
                d[2 * x + 1] = v[x];
            }
        }
        return;
    }
    const int ri = format == HWENC_RGBX ? 0 : 2, bi = format == HWENC_RGBX ? 2 : 0;
    for (int r = 0; r + 1 < h; r += 2) {
        const uint8_t *a = src + (size_t)r * stride, *b = a + stride;
        uint8_t *y0 = y + (size_t)r * ys, *y1 = y0 + ys, *d = uv + (size_t)(r / 2) * uvs;
        for (int x = 0; x + 1 < w; x += 2) {
            const uint8_t *p[4] = {a + x * 4, a + x * 4 + 4, b + x * 4, b + x * 4 + 4};
            int rs = 0, gs = 0, bs = 0;
            for (int k = 0; k < 4; k++) {
                const int R = p[k][ri], G = p[k][1], B = p[k][bi];
                const int Y = ((66 * R + 129 * G + 25 * B + 128) >> 8) + 16;
                (k < 2 ? y0 : y1)[x + (k & 1)] = (uint8_t)Y;
                rs += R;
                gs += G;
                bs += B;
            }
            rs = (rs + 2) >> 2;
            gs = (gs + 2) >> 2;
            bs = (bs + 2) >> 2;
            d[x] = (uint8_t)(((-38 * rs - 74 * gs + 112 * bs + 128) >> 8) + 128);
            d[x + 1] = (uint8_t)(((112 * rs - 94 * gs - 18 * bs + 128) >> 8) + 128);
        }
    }
}
