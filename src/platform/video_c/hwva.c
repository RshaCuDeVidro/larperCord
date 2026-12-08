// VA-API (Linux: Intel/AMD): o encoder H.264 e o conversor da captura (VPP).
//
// libva.so.2 e libva-drm.so.2 são carregadas na hora (o app roda em máquina
// sem libva); dos cabeçalhos do libva (third_party/libva) só vêm os tipos.
// Cada encoder abre o primeiro /dev/dri/renderD* cujo driver faz o que
// precisa (num notebook com Intel + NVIDIA, cada placa é um renderD).
//
// Encoder: I e P (cada P referencia só o anterior), GOP infinito (IDR só no
// começo e quando pedirem: o app pede a cada 3 s na tela), taxa com teto num
// buffer de meio segundo e sem bits de enchimento, um quadro por vez (sem
// fila). Constrained Baseline primeiro (o perfil que o app manda), Main se o
// driver não tiver. SPS/PPS gerados aqui (cabeçalhos "packed") antes de cada
// IDR quando o driver aceita; senão o driver gera. Não dá pra testar em toda
// placa: o vaenc_open codifica 3 quadros sintéticos e confere os NALs de cada
// um e, com o decodificador do autoteste ligado (hwva_set_dec_ops: o app usa
// o do FFmpeg), a imagem (PSNR >= 30 dB); se não bater, o encoder não abre e o
// app codifica no processador em vez de mandar lixo pra quem assiste.
//
// O SPS/PPS daqui é lido de volta pelo leitor de cabeçalhos no teste sem
// placa (hwva_test_headers).
#include <dlfcn.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <va/va.h>
#include <va/va_drmcommon.h>
#include <va/va_vpp.h>

#include "hwenc.h"
#include "hwva.h"

#if defined(__x86_64__)
#include <cpuid.h>
#include <immintrin.h>
#endif

static void set_err(char *err, int errlen, const char *fmt, const char *a) {
    if (err && errlen > 0) snprintf(err, errlen, fmt, a);
}

// ---------------------------------------------------------------- libva

typedef VADisplay (*get_display_drm_fn)(int fd);

#define VA_FUNCS(X)                                                                                                          \
    X(Initialize) X(Terminate) X(QueryVendorString) X(ErrorStr) X(MaxNumProfiles) X(MaxNumEntrypoints) X(QueryConfigProfiles) \
    X(QueryConfigEntrypoints) X(GetConfigAttributes) X(CreateConfig) X(DestroyConfig) X(CreateSurfaces) X(DestroySurfaces)  \
    X(CreateContext) X(DestroyContext) X(CreateBuffer) X(DestroyBuffer) X(MapBuffer) X(UnmapBuffer) X(BeginPicture)         \
    X(RenderPicture) X(EndPicture) X(SyncSurface) X(DeriveImage) X(CreateImage) X(DestroyImage) X(GetImage) X(PutImage)     \
    X(SetErrorCallback) X(SetInfoCallback)

static struct {
    pthread_once_t once;
    int ok;
    char err[160];
    get_display_drm_fn GetDisplayDRM;
#define DECL(n) __typeof__(va##n) *n;
    VA_FUNCS(DECL)
#undef DECL
} va = {PTHREAD_ONCE_INIT};

static void va_load(void) {
    // nunca descarrega: drivers de vídeo não gostam de dlclose
    void *h = dlopen("libva.so.2", RTLD_NOW | RTLD_LOCAL);
    void *hd = h ? dlopen("libva-drm.so.2", RTLD_NOW | RTLD_LOCAL) : NULL;
    if (!h || !hd) {
        snprintf(va.err, sizeof va.err, "libva não encontrada (pacote libva2/libva-drm2)");
        return;
    }
#define LOAD(n)                                                                     \
    if (!(va.n = (__typeof__(va.n))dlsym(h, "va" #n))) {                            \
        snprintf(va.err, sizeof va.err, "libva antiga demais (sem va%s)", #n);      \
        return;                                                                     \
    }
    VA_FUNCS(LOAD)
#undef LOAD
    va.GetDisplayDRM = (get_display_drm_fn)dlsym(hd, "vaGetDisplayDRM");
    if (!va.GetDisplayDRM) {
        snprintf(va.err, sizeof va.err, "libva-drm sem vaGetDisplayDRM");
        return;
    }
    va.ok = 1;
}

typedef struct {
    int fd;
    VADisplay dpy;
} va_dev;

// Confere se o driver aberto serve; 1 = serve (senão o motivo em why).
typedef int (*dev_check_fn)(VADisplay dpy, char *why, int whylen);

static void va_close_dev(va_dev *dev) {
    if (dev->dpy) va.Terminate(dev->dpy);
    if (dev->fd >= 0) close(dev->fd);
    dev->dpy = NULL;
    dev->fd = -1;
}

static int va_open_dev(va_dev *dev, dev_check_fn check, char *err, int errlen) {
    dev->fd = -1;
    dev->dpy = NULL;
    pthread_once(&va.once, va_load);
    if (!va.ok) {
        set_err(err, errlen, "%s", va.err);
        return -1;
    }
    char why[200] = "nenhuma placa de vídeo (/dev/dri/renderD*)";
    for (int i = 128; i < 136; i++) {
        char path[32];
        snprintf(path, sizeof path, "/dev/dri/renderD%d", i);
        int fd = open(path, O_RDWR | O_CLOEXEC);
        if (fd < 0) continue;
        VADisplay dpy = va.GetDisplayDRM(fd);
        if (!dpy) {
            close(fd);
            continue;
        }
        // o libva escreve "libva info: ..." no stderr a cada vaInitialize
        va.SetErrorCallback(dpy, NULL, NULL);
        va.SetInfoCallback(dpy, NULL, NULL);
        int major = 0, minor = 0;
        if (va.Initialize(dpy, &major, &minor) != VA_STATUS_SUCCESS) {
            snprintf(why, sizeof why, "%s: driver VA-API não carregou", path);
            va.Terminate(dpy);
            close(fd);
            continue;
        }
        char w[160] = "";
        if (!check(dpy, w, sizeof w)) {
            const char *vendor = va.QueryVendorString(dpy);
            snprintf(why, sizeof why, "%s (%.60s): %s", path, vendor ? vendor : "?", w);
            va.Terminate(dpy);
            close(fd);
            continue;
        }
        dev->fd = fd;
        dev->dpy = dpy;
        return 0;
    }
    set_err(err, errlen, "%s", why);
    return -1;
}

// Entrypoints do perfil (0 se não suportado)
static int va_entrypoints(VADisplay dpy, VAProfile prof, VAEntrypoint *eps, int max) {
    int n = va.MaxNumEntrypoints(dpy);
    if (n <= 0) return 0;
    VAEntrypoint *tmp = calloc((size_t)n, sizeof *tmp);
    if (!tmp) return 0;
    int got = 0;
    if (va.QueryConfigEntrypoints(dpy, prof, tmp, &got) != VA_STATUS_SUCCESS) got = 0;
    if (got > max) got = max;
    memcpy(eps, tmp, (size_t)got * sizeof *tmp);
    free(tmp);
    return got;
}

static int va_has(VADisplay dpy, VAProfile prof, VAEntrypoint ep) {
    VAEntrypoint eps[32];
    int n = va_entrypoints(dpy, prof, eps, 32);
    for (int i = 0; i < n; i++)
        if (eps[i] == ep) return 1;
    return 0;
}

// "Intel iHD driver ...", "Mesa Gallium driver ... for AMD Radeon ..." -> fabricante
// ---------------------------------------------------------------- dispositivo compartilhado
// Conversor da captura (vapp) e encoders no mesmo VADisplay: a superfície que
// o VPP preenche entra direto no encoder. Aberto pelo vapp (que confere VPP e
// encoder H.264 no mesmo driver); os encoders abertos enquanto ele existe usam.

static pthread_mutex_t g_shared_lock = PTHREAD_MUTEX_INITIALIZER;
static va_dev g_shared = {-1, NULL};
static int g_shared_refs;

static int enc_check(VADisplay dpy, char *why, int whylen);

static int vpp_and_enc_check(VADisplay dpy, char *why, int whylen) {
    if (!va_has(dpy, VAProfileNone, VAEntrypointVideoProc)) {
        snprintf(why, whylen, "o driver não tem o processador de vídeo (VPP)");
        return 0;
    }
    return enc_check(dpy, why, whylen);
}

// Abre (ou só conta mais um) o dispositivo compartilhado. 0 = ok.
static int shared_acquire(char *err, int errlen) {
    pthread_mutex_lock(&g_shared_lock);
    int rc = 0;
    if (g_shared_refs == 0) rc = va_open_dev(&g_shared, vpp_and_enc_check, err, errlen);
    if (rc == 0) g_shared_refs++;
    pthread_mutex_unlock(&g_shared_lock);
    return rc;
}

// Se o compartilhado está aberto (tem um vapp vivo), entra nele. 1 = entrou.
static int shared_try(va_dev *dev) {
    pthread_mutex_lock(&g_shared_lock);
    const int ok = g_shared_refs > 0;
    if (ok) {
        g_shared_refs++;
        *dev = g_shared;
    }
    pthread_mutex_unlock(&g_shared_lock);
    return ok;
}

static void shared_release(void) {
    pthread_mutex_lock(&g_shared_lock);
    if (g_shared_refs > 0 && --g_shared_refs == 0) va_close_dev(&g_shared);
    pthread_mutex_unlock(&g_shared_lock);
}

static const char *vendor_short(const char *v) {
    if (!v) return "?";
    if (strstr(v, "Intel")) return "Intel";
    if (strstr(v, "AMD") || strstr(v, "Radeon") || strstr(v, "radeonsi")) return "AMD";
    if (strstr(v, "NVIDIA") || strstr(v, "NVDEC") || strstr(v, "nouveau")) return "NVIDIA";
    return NULL;
}

// ------------------------------------------------- cópia da memória do vídeo

// Imagens mapeadas do vídeo costumam ser memória sem cache (write-combining):
// ler com memcpy normal é ~10x mais lento. MOVNTDQA (SSE4.1) lê de 16 em 16
// bytes direto pra um buffer pequeno (no cache) e de lá vai pro destino.
#if defined(__x86_64__)
static int cpu_sse41(void) {
    static int v = -1;
    if (v < 0) {
        unsigned a, b, c, d;
        v = __get_cpuid(1, &a, &b, &c, &d) && (c & bit_SSE4_1) ? 1 : 0;
    }
    return v;
}

__attribute__((target("sse4.1"))) static void copy_row_stream(uint8_t *dst, const uint8_t *src, size_t n, uint8_t *bounce) {
    // alinha pra baixo: os bytes lidos a mais ficam na mesma página (nunca falham)
    const uintptr_t mis = (uintptr_t)src & 15;
    const uint8_t *s = src - mis;
    const size_t chunks = (n + mis + 15) / 16;
    __m128i *b = (__m128i *)bounce;
    for (size_t i = 0; i < chunks; i++) b[i] = _mm_stream_load_si128((__m128i *)(s + i * 16));
    memcpy(dst, bounce + mis, n);
}
#endif

// bounce: alinhado em 16 bytes, com pelo menos w + 32 bytes
static void copy_plane(uint8_t *dst, size_t dpitch, const uint8_t *src, size_t spitch, size_t w, size_t h, uint8_t *bounce) {
#if defined(__x86_64__)
    if (bounce && cpu_sse41()) {
        for (size_t y = 0; y < h; y++) copy_row_stream(dst + y * dpitch, src + y * spitch, w, bounce);
        return;
    }
#endif
    for (size_t y = 0; y < h; y++) memcpy(dst + y * dpitch, src + y * spitch, w);
}

// ----------------------------------------------------- leitura de bits (RBSP)

typedef struct {
    const uint8_t *p;
    int len; // bytes
    int pos; // bits
    int err;
} br;

static uint32_t br_u(br *b, int n) {
    uint32_t v = 0;
    for (int i = 0; i < n; i++) {
        if (b->pos >= b->len * 8) {
            b->err = 1;
            return 0;
        }
        v = (v << 1) | ((b->p[b->pos >> 3] >> (7 - (b->pos & 7))) & 1u);
        b->pos++;
    }
    return v;
}

static uint32_t br_ue(br *b) {
    int zeros = 0;
    while (!br_u(b, 1)) {
        if (b->err || ++zeros > 31) {
            b->err = 1;
            return 0;
        }
    }
    if (!zeros) return 0;
    return ((1u << zeros) - 1) + br_u(b, zeros);
}

static int32_t br_se(br *b) {
    uint32_t k = br_ue(b);
    return (k & 1) ? (int32_t)((k + 1) / 2) : -(int32_t)(k / 2);
}

// more_rbsp_data(): ainda tem algo antes do bit de parada?
static int br_more(br *b) {
    int last = b->len * 8 - 1;
    while (last >= 0 && !((b->p[last >> 3] >> (7 - (last & 7))) & 1)) last--;
    return b->pos < last;
}

// Tira os bytes de prevenção (00 00 03 -> 00 00). Retorna o tamanho.
static int unescape(const uint8_t *src, int n, uint8_t *dst) {
    int o = 0, zeros = 0;
    for (int i = 0; i < n; i++) {
        if (zeros >= 2 && src[i] == 3) {
            zeros = 0;
            continue;
        }
        dst[o++] = src[i];
        zeros = src[i] == 0 ? zeros + 1 : 0;
    }
    return o;
}

static const uint8_t *find_sc(const uint8_t *p, const uint8_t *end) {
    for (; p + 3 <= end; p++)
        if (p[0] == 0 && p[1] == 0 && p[2] == 1) return p;
    return end;
}

// --------------------------------------------------------------- SPS / PPS

static const uint8_t zz4[16] = {0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15};
static const uint8_t zz8[64] = {0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,  12, 19, 26, 33, 40, 48,
                                41, 34, 27, 20, 13, 6,  7,  14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23,
                                30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63};
// Tabelas 7-3 e 7-4 (na ordem zigue-zague)
static const uint8_t def4_intra[16] = {6, 13, 13, 20, 20, 20, 28, 28, 28, 28, 32, 32, 32, 37, 37, 42};
static const uint8_t def4_inter[16] = {10, 14, 14, 20, 20, 20, 24, 24, 24, 24, 27, 27, 27, 30, 30, 34};
static const uint8_t def8_intra[64] = {6,  10, 10, 13, 11, 13, 16, 16, 16, 16, 18, 18, 18, 18, 18, 23, 23, 23, 23, 23, 23, 25,
                                       25, 25, 25, 25, 25, 25, 27, 27, 27, 27, 27, 27, 27, 27, 29, 29, 29, 29, 29, 29, 29, 31,
                                       31, 31, 31, 31, 31, 33, 33, 33, 33, 33, 36, 36, 36, 36, 38, 38, 38, 40, 40, 42};
static const uint8_t def8_inter[64] = {9,  13, 13, 15, 13, 15, 17, 17, 17, 17, 19, 19, 19, 19, 19, 21, 21, 21, 21, 21, 21, 22,
                                       22, 22, 22, 22, 22, 22, 24, 24, 24, 24, 24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 27,
                                       27, 27, 27, 27, 27, 28, 28, 28, 28, 28, 30, 30, 30, 30, 32, 32, 32, 33, 33, 35};

// as listas ficam em ordem raster (é o que o VAIQMatrixBufferH264 espera)
static void default4(uint8_t *out, int intra) {
    for (int j = 0; j < 16; j++) out[zz4[j]] = intra ? def4_intra[j] : def4_inter[j];
}
static void default8(uint8_t *out, int intra) {
    for (int j = 0; j < 64; j++) out[zz8[j]] = intra ? def8_intra[j] : def8_inter[j];
}

// scaling_list(); 1 = "use a lista padrão" (useDefaultScalingMatrixFlag)
static int scaling_list(br *b, uint8_t *out, int size) {
    const uint8_t *scan = size == 16 ? zz4 : zz8;
    int last = 8, next = 8;
    for (int j = 0; j < size; j++) {
        if (next) {
            const int delta = br_se(b);
            next = ((last + delta) % 256 + 256) % 256;
            if (j == 0 && next == 0) return 1;
        }
        out[scan[j]] = (uint8_t)(next ? next : last);
        last = out[scan[j]];
    }
    return 0;
}

typedef struct {
    int profile_idc, constraint, level_idc, id;
    int chroma_format_idc, separate_colour_plane, bit_depth_luma, bit_depth_chroma;
    int scaling_present;
    uint8_t sl4[6][16], sl8[6][64]; // já com a regra A aplicada (ou planas)
    int log2_max_frame_num, poc_type, log2_max_poc_lsb, delta_pic_order_always_zero;
    int offset_for_non_ref_pic, offset_for_top_to_bottom_field, num_ref_frames_in_poc_cycle;
    int offset_for_ref_frame[256];
    int max_num_ref_frames, gaps_allowed;
    int mb_w, map_h, frame_mbs_only, mbaff, direct_8x8;
    int crop_l, crop_r, crop_t, crop_b; // em pixels
    // VUI (só pra conferir o que o encoder gera; -1 = ausente)
    int vui, vui_full_range, vui_primaries, vui_transfer, vui_matrix;
    uint32_t vui_num_units, vui_time_scale;
    int vui_mv_over_bounds, vui_reorder, vui_max_dec;
} h264_sps;

typedef struct {
    int id, sps_id, cabac, bottom_field_pic_order, num_ref_idx_default[2];
    int weighted_pred, weighted_bipred_idc, pic_init_qp, pic_init_qs, chroma_qp_index_offset, second_chroma_qp_index_offset;
    int deblocking_filter_control_present, constrained_intra_pred, redundant_pic_cnt_present;
    int transform_8x8, scaling_present;
    int sl_present[12], sl_default[12];
    uint8_t sl4[6][16], sl8[6][64];
} h264_pps;

static void skip_hrd(br *b) {
    const uint32_t n = br_ue(b) + 1;
    br_u(b, 8); // bit_rate_scale, cpb_size_scale
    for (uint32_t i = 0; i < n && i < 32 && !b->err; i++) {
        br_ue(b);
        br_ue(b);
        br_u(b, 1);
    }
    br_u(b, 20); // 4 campos de 5 bits
}

static void parse_vui(br *b, h264_sps *s) {
    s->vui = 1;
    if (br_u(b, 1) && br_u(b, 8) == 255) br_u(b, 32); // aspect_ratio_idc, sar
    if (br_u(b, 1)) br_u(b, 1);                       // overscan
    if (br_u(b, 1)) {
        br_u(b, 3); // video_format
        s->vui_full_range = (int)br_u(b, 1);
        if (br_u(b, 1)) {
            s->vui_primaries = (int)br_u(b, 8);
            s->vui_transfer = (int)br_u(b, 8);
            s->vui_matrix = (int)br_u(b, 8);
        }
    }
    if (br_u(b, 1)) {
        br_ue(b);
        br_ue(b);
    }
    if (br_u(b, 1)) {
        s->vui_num_units = br_u(b, 32);
        s->vui_time_scale = br_u(b, 32);
        br_u(b, 1);
    }
    const int nal_hrd = (int)br_u(b, 1);
    if (nal_hrd) skip_hrd(b);
    const int vcl_hrd = (int)br_u(b, 1);
    if (vcl_hrd) skip_hrd(b);
    if (nal_hrd || vcl_hrd) br_u(b, 1);
    br_u(b, 1); // pic_struct_present_flag
    if (br_u(b, 1)) {
        s->vui_mv_over_bounds = (int)br_u(b, 1);
        br_ue(b);
        br_ue(b);
        br_ue(b);
        br_ue(b);
        const uint32_t reorder = br_ue(b), max_dec = br_ue(b);
        s->vui_reorder = reorder > 16 ? -1 : (int)reorder;
        s->vui_max_dec = max_dec > 16 ? -1 : (int)max_dec;
    }
}

// b posicionado depois do byte do NAL. 0 = ok.
static int parse_sps(br *b, h264_sps *s) {
    memset(s, 0, sizeof *s);
    s->vui_full_range = s->vui_primaries = s->vui_transfer = s->vui_matrix = -1;
    s->vui_mv_over_bounds = s->vui_reorder = s->vui_max_dec = -1;
    s->profile_idc = (int)br_u(b, 8);
    s->constraint = (int)br_u(b, 8);
    s->level_idc = (int)br_u(b, 8);
    s->id = (int)br_ue(b);
    if (s->id > 31) return -1;
    s->chroma_format_idc = 1;
    s->bit_depth_luma = s->bit_depth_chroma = 8;
    for (int i = 0; i < 6; i++) memset(s->sl4[i], 16, 16), memset(s->sl8[i], 16, 64);
    const int p = s->profile_idc;
    if (p == 100 || p == 110 || p == 122 || p == 244 || p == 44 || p == 83 || p == 86 || p == 118 || p == 128 || p == 138 ||
        p == 139 || p == 134 || p == 135) {
        s->chroma_format_idc = (int)br_ue(b);
        if (s->chroma_format_idc > 3) return -1;
        if (s->chroma_format_idc == 3) s->separate_colour_plane = (int)br_u(b, 1);
        const uint32_t bdl = br_ue(b), bdc = br_ue(b);
        if (bdl > 6 || bdc > 6) return -1; // até 14 bits (e a conta do qp não estoura)
        s->bit_depth_luma = 8 + (int)bdl;
        s->bit_depth_chroma = 8 + (int)bdc;
        br_u(b, 1); // qpprime_y_zero_transform_bypass_flag
        s->scaling_present = (int)br_u(b, 1);
        if (s->scaling_present) {
            const int n = s->chroma_format_idc != 3 ? 8 : 12;
            for (int i = 0; i < n; i++) {
                const int present = (int)br_u(b, 1);
                if (i < 6) {
                    // regra A: 0 e 3 caem na padrão, as outras repetem a anterior
                    if (present) {
                        if (scaling_list(b, s->sl4[i], 16)) default4(s->sl4[i], i < 3);
                    } else if (i == 0 || i == 3)
                        default4(s->sl4[i], i == 0);
                    else
                        memcpy(s->sl4[i], s->sl4[i - 1], 16);
                } else {
                    const int k = i - 6;
                    if (present) {
                        if (scaling_list(b, s->sl8[k], 64)) default8(s->sl8[k], k % 2 == 0);
                    } else if (k < 2)
                        default8(s->sl8[k], k == 0);
                    else
                        memcpy(s->sl8[k], s->sl8[k - 2], 64);
                }
            }
            for (int k = n - 6; k < 6; k++) memcpy(s->sl8[k], s->sl8[k - 2], 64);
        }
    }
    s->log2_max_frame_num = 4 + (int)br_ue(b);
    if (s->log2_max_frame_num > 16) return -1;
    s->poc_type = (int)br_ue(b);
    if (s->poc_type == 0) {
        s->log2_max_poc_lsb = 4 + (int)br_ue(b);
        if (s->log2_max_poc_lsb > 16) return -1;
    } else if (s->poc_type == 1) {
        s->delta_pic_order_always_zero = (int)br_u(b, 1);
        s->offset_for_non_ref_pic = br_se(b);
        s->offset_for_top_to_bottom_field = br_se(b);
        s->num_ref_frames_in_poc_cycle = (int)br_ue(b);
        if (s->num_ref_frames_in_poc_cycle > 255) return -1;
        for (int i = 0; i < s->num_ref_frames_in_poc_cycle; i++) s->offset_for_ref_frame[i] = br_se(b);
    } else if (s->poc_type != 2)
        return -1;
    s->max_num_ref_frames = (int)br_ue(b);
    if (s->max_num_ref_frames > 16) return -1;
    s->gaps_allowed = (int)br_u(b, 1);
    s->mb_w = 1 + (int)br_ue(b);
    s->map_h = 1 + (int)br_ue(b);
    if (s->mb_w > 1024 || s->map_h > 1024) return -1;
    s->frame_mbs_only = (int)br_u(b, 1);
    if (!s->frame_mbs_only) s->mbaff = (int)br_u(b, 1);
    s->direct_8x8 = (int)br_u(b, 1);
    if (br_u(b, 1)) {
        // unidades de corte: 2 pixels na horizontal, 2 (ou 4 com campos) na vertical (4:2:0)
        // o br_ue vai até 2^32-1: virado int direto dava corte negativo, que
        // passava na conta abaixo e virava deslocamento fora da imagem no Map
        // (quem transmite podia derrubar quem assiste pelo VA-API). Limita antes
        // de multiplicar: a imagem tem no máximo 1024 macroblocos (16384 px)
        const unsigned cx = 2u, cy = 2u * (2u - (unsigned)s->frame_mbs_only);
        uint32_t crop[4];
        for (int k = 0; k < 4; k++) {
            crop[k] = br_ue(b);
            if (crop[k] > 8192) return -1;
        }
        s->crop_l = (int)(cx * crop[0]);
        s->crop_r = (int)(cx * crop[1]);
        s->crop_t = (int)(cy * crop[2]);
        s->crop_b = (int)(cy * crop[3]);
        if (s->crop_l + s->crop_r >= s->mb_w * 16 || s->crop_t + s->crop_b >= s->map_h * 16 * (2 - s->frame_mbs_only)) return -1;
    }
    if (b->err) return -1;
    if (br_u(b, 1)) {
        // a VUI não faz falta pra decodificar: erro nela não invalida o SPS
        parse_vui(b, s);
        b->err = 0;
    }
    return 0;
}

static int parse_pps(br *b, h264_pps *p, h264_sps *const *sps_tab) {
    memset(p, 0, sizeof *p);
    p->id = (int)br_ue(b);
    p->sps_id = (int)br_ue(b);
    if (p->id > 255 || p->sps_id > 31) return -1;
    p->cabac = (int)br_u(b, 1);
    p->bottom_field_pic_order = (int)br_u(b, 1);
    if (br_ue(b) != 0) return -1; // grupos de fatias (FMO): nenhum encoder nosso usa e o VA-API não suporta
    p->num_ref_idx_default[0] = 1 + (int)br_ue(b);
    p->num_ref_idx_default[1] = 1 + (int)br_ue(b);
    if (p->num_ref_idx_default[0] > 32 || p->num_ref_idx_default[1] > 32) return -1;
    p->weighted_pred = (int)br_u(b, 1);
    p->weighted_bipred_idc = (int)br_u(b, 2);
    p->pic_init_qp = 26 + br_se(b);
    p->pic_init_qs = 26 + br_se(b);
    p->chroma_qp_index_offset = br_se(b);
    p->deblocking_filter_control_present = (int)br_u(b, 1);
    p->constrained_intra_pred = (int)br_u(b, 1);
    p->redundant_pic_cnt_present = (int)br_u(b, 1);
    p->second_chroma_qp_index_offset = p->chroma_qp_index_offset;
    if (b->err) return -1;
    if (br_more(b)) {
        p->transform_8x8 = (int)br_u(b, 1);
        p->scaling_present = (int)br_u(b, 1);
        if (p->scaling_present) {
            const h264_sps *s = sps_tab[p->sps_id];
            const int chroma = s ? s->chroma_format_idc : 1;
            const int n = 6 + (chroma != 3 ? 2 : 6) * p->transform_8x8;
            for (int i = 0; i < n; i++) {
                p->sl_present[i] = (int)br_u(b, 1);
                if (p->sl_present[i])
                    p->sl_default[i] = i < 6 ? scaling_list(b, p->sl4[i], 16) : scaling_list(b, p->sl8[i - 6], 64);
            }
        }
        p->second_chroma_qp_index_offset = br_se(b);
    }
    return b->err ? -1 : 0;
}

// Matrizes do quadro (8.5.6): as do PPS com as regras de reserva A/B.
static void resolve_scaling(const h264_sps *s, const h264_pps *p, uint8_t sl4[6][16], uint8_t sl8[2][64]) {
    if (!p->scaling_present) {
        memcpy(sl4, s->sl4, 6 * 16);
        memcpy(sl8[0], s->sl8[0], 64);
        memcpy(sl8[1], s->sl8[1], 64);
        return;
    }
    // regra A (SPS sem matriz): listas ausentes viram a padrão; regra B: viram as do SPS
    const int rule_a = !s->scaling_present;
    for (int i = 0; i < 6; i++) {
        if (p->sl_present[i]) {
            if (p->sl_default[i]) default4(sl4[i], i < 3);
            else memcpy(sl4[i], p->sl4[i], 16);
        } else if (i == 0 || i == 3) {
            if (rule_a) default4(sl4[i], i == 0);
            else memcpy(sl4[i], s->sl4[i], 16);
        } else
            memcpy(sl4[i], sl4[i - 1], 16);
    }
    for (int k = 0; k < 2; k++) {
        if (p->sl_present[6 + k]) {
            if (p->sl_default[6 + k]) default8(sl8[k], k == 0);
            else memcpy(sl8[k], p->sl8[k], 64);
        } else if (rule_a)
            default8(sl8[k], k == 0);
        else
            memcpy(sl8[k], s->sl8[k], 64);
    }
}

// ----------------------------------------------------------- cabeçalho da fatia

enum { SL_P = 0, SL_B = 1, SL_I = 2, SL_SP = 3, SL_SI = 4 };

typedef struct {
    int nal_type, nal_ref_idc, idr;
    int first_mb, slice_type, pps_id, frame_num, idr_pic_id, poc_lsb, delta_poc_bottom, delta_poc[2];
    int num_ref_idx[2];
    int nmod;
    struct {
        int idc, val;
    } mod[40];
    int luma_denom, chroma_denom;
    int lw_flag[32], lw[32], lo[32], cw_flag[32], cw[32][2], co[32][2];
    int long_term_reference_flag, adaptive, nmmco;
    struct {
        int op, a, b;
    } mmco[72];
    int cabac_init_idc, slice_qp_delta, disable_deblocking, alpha, beta;
    int header_bits; // do começo do NAL (com o byte do cabeçalho) até o fim do cabeçalho da fatia, sem os bytes de prevenção
} h264_slice;

// b começa no byte do cabeçalho do NAL. 0 = ok.
static int parse_slice(br *b, h264_slice *sh, h264_pps *const *pps_tab, h264_sps *const *sps_tab) {
    memset(sh, 0, sizeof *sh);
    br_u(b, 1);
    sh->nal_ref_idc = (int)br_u(b, 2);
    sh->nal_type = (int)br_u(b, 5);
    sh->idr = sh->nal_type == 5;
    const uint32_t first_mb = br_ue(b);
    const uint32_t slice_type = br_ue(b);
    if (slice_type > 9) return -1;
    sh->slice_type = (int)(slice_type % 5);
    sh->pps_id = (int)br_ue(b);
    if (b->err || sh->pps_id > 255 || !pps_tab[sh->pps_id]) return -1;
    const h264_pps *p = pps_tab[sh->pps_id];
    const h264_sps *s = sps_tab[p->sps_id];
    if (!s) return -1;
    // tudo que vai pro driver é conferido antes: um valor fora da faixa do
    // padrão chegava cru nos parâmetros da fatia (e o que o driver faz com isso
    // depende do driver)
    const uint32_t pic_mbs = (uint32_t)s->mb_w * (uint32_t)s->map_h * (s->frame_mbs_only ? 1u : 2u);
    if (first_mb * (s->mbaff ? 2u : 1u) >= pic_mbs) return -1;
    sh->first_mb = (int)first_mb;
    if (s->separate_colour_plane) br_u(b, 2);
    sh->frame_num = (int)br_u(b, s->log2_max_frame_num);
    if (!s->frame_mbs_only && br_u(b, 1)) return -1; // field_pic_flag: campos não são suportados
    if (sh->idr) {
        const uint32_t id = br_ue(b);
        if (id > 65535) return -1;
        sh->idr_pic_id = (int)id;
    }
    if (s->poc_type == 0) {
        sh->poc_lsb = (int)br_u(b, s->log2_max_poc_lsb);
        if (p->bottom_field_pic_order) sh->delta_poc_bottom = br_se(b);
    }
    if (s->poc_type == 1 && !s->delta_pic_order_always_zero) {
        sh->delta_poc[0] = br_se(b);
        if (p->bottom_field_pic_order) sh->delta_poc[1] = br_se(b);
    }
    if (p->redundant_pic_cnt_present && br_ue(b) != 0) return -1; // fatia redundante: ignora
    const int st = sh->slice_type;
    if (st == SL_B) br_u(b, 1); // direct_spatial_mv_pred_flag
    sh->num_ref_idx[0] = p->num_ref_idx_default[0];
    sh->num_ref_idx[1] = p->num_ref_idx_default[1];
    if (st == SL_P || st == SL_SP || st == SL_B) {
        if (br_u(b, 1)) {
            const uint32_t n0 = br_ue(b), n1 = st == SL_B ? br_ue(b) : 0;
            if (n0 > 31 || n1 > 31) return -1;
            sh->num_ref_idx[0] = 1 + (int)n0;
            if (st == SL_B) sh->num_ref_idx[1] = 1 + (int)n1;
        }
        if (sh->num_ref_idx[0] < 1 || sh->num_ref_idx[0] > 32 || sh->num_ref_idx[1] > 32) return -1;
    }
    if (st != SL_I && st != SL_SI) {
        // ref_pic_list_modification() (só a lista 0: fatias B não são suportadas)
        if (st == SL_B) return -2;
        if (br_u(b, 1)) {
            for (;;) {
                const int idc = (int)br_ue(b);
                if (b->err || idc > 3) return -1;
                if (idc == 3) break;
                if (sh->nmod >= (int)(sizeof sh->mod / sizeof sh->mod[0])) return -1;
                const uint32_t val = br_ue(b);
                // abs_diff_pic_num_minus1 < MaxPicNum; long_term_pic_num < 2^16 aqui
                if (val > 65535) return -1;
                sh->mod[sh->nmod].idc = idc;
                sh->mod[sh->nmod].val = (int)val;
                sh->nmod++;
            }
        }
    }
    if (p->weighted_pred && (st == SL_P || st == SL_SP)) {
        // pred_weight_table() da lista 0; ausentes ficam no padrão (2^denom, 0)
        sh->luma_denom = (int)br_ue(b);
        sh->chroma_denom = s->chroma_format_idc ? (int)br_ue(b) : 0;
        if (sh->luma_denom > 7 || sh->chroma_denom > 7) return -1;
        for (int i = 0; i < sh->num_ref_idx[0]; i++) {
            sh->lw[i] = 1 << sh->luma_denom;
            sh->cw[i][0] = sh->cw[i][1] = 1 << sh->chroma_denom;
            if ((sh->lw_flag[i] = (int)br_u(b, 1))) {
                sh->lw[i] = br_se(b);
                sh->lo[i] = br_se(b);
                if (sh->lw[i] < -128 || sh->lw[i] > 127 || sh->lo[i] < -128 || sh->lo[i] > 127) return -1;
            }
            if (s->chroma_format_idc && (sh->cw_flag[i] = (int)br_u(b, 1))) {
                for (int j = 0; j < 2; j++) {
                    sh->cw[i][j] = br_se(b);
                    sh->co[i][j] = br_se(b);
                    if (sh->cw[i][j] < -128 || sh->cw[i][j] > 127 || sh->co[i][j] < -128 || sh->co[i][j] > 127) return -1;
                }
            }
        }
    }
    if (sh->nal_ref_idc) {
        // dec_ref_pic_marking()
        if (sh->idr) {
            br_u(b, 1); // no_output_of_prior_pics_flag
            sh->long_term_reference_flag = (int)br_u(b, 1);
        } else if ((sh->adaptive = (int)br_u(b, 1))) {
            for (;;) {
                const int op = (int)br_ue(b);
                if (b->err || op > 6) return -1;
                if (op == 0) break;
                if (sh->nmmco >= (int)(sizeof sh->mmco / sizeof sh->mmco[0])) return -1;
                uint32_t a = 0, bb = 0;
                if (op == 1 || op == 3) a = br_ue(b); // difference_of_pic_nums_minus1
                if (op == 2) a = br_ue(b);            // long_term_pic_num
                if (op == 3 || op == 6) {
                    if (op == 6) a = br_ue(b); // long_term_frame_idx
                    else bb = br_ue(b);
                }
                if (op == 4) a = br_ue(b); // max_long_term_frame_idx_plus1
                if (a > 65535 || bb > 65535) return -1;
                sh->mmco[sh->nmmco].op = op;
                sh->mmco[sh->nmmco].a = (int)a;
                sh->mmco[sh->nmmco].b = (int)bb;
                sh->nmmco++;
            }
        }
    }
    if (p->cabac && st != SL_I && st != SL_SI) {
        const uint32_t idc = br_ue(b);
        if (idc > 2) return -1;
        sh->cabac_init_idc = (int)idc;
    }
    sh->slice_qp_delta = br_se(b);
    {
        const int qp = p->pic_init_qp + sh->slice_qp_delta;
        if (qp < -6 * (s->bit_depth_luma - 8) || qp > 51) return -1;
    }
    if (st == SL_SP || st == SL_SI) return -2;
    if (p->deblocking_filter_control_present) {
        const uint32_t dis = br_ue(b);
        if (dis > 2) return -1;
        sh->disable_deblocking = (int)dis;
        if (sh->disable_deblocking != 1) {
            sh->alpha = br_se(b);
            sh->beta = br_se(b);
            if (sh->alpha < -6 || sh->alpha > 6 || sh->beta < -6 || sh->beta > 6) return -1;
        }
    }
    sh->header_bits = b->pos;
    return b->err ? -1 : 0;
}

// Uma referência vazia nas listas do VA-API.
static void va_pic_invalid(VAPictureH264 *v) {
    memset(v, 0, sizeof *v);
    v->picture_id = VA_INVALID_SURFACE;
    v->flags = VA_PICTURE_H264_INVALID;
}

// ---------------------------------------------------------- escrita de bits

typedef struct {
    uint8_t buf[256];
    int bits;
} bw;

static void bw_u(bw *w, int n, uint32_t v) {
    for (int i = n - 1; i >= 0; i--) {
        if (w->bits < (int)sizeof w->buf * 8 && ((v >> i) & 1)) w->buf[w->bits >> 3] |= (uint8_t)(0x80 >> (w->bits & 7));
        w->bits++;
    }
}

static void bw_ue(bw *w, uint32_t v) {
    const uint64_t x = (uint64_t)v + 1;
    int len = 0;
    while ((x >> (len + 1)) != 0) len++;
    bw_u(w, len, 0);
    bw_u(w, len + 1, (uint32_t)x); // len <= 31 pros valores daqui
}

static void bw_se(bw *w, int32_t v) {
    bw_ue(w, v > 0 ? (uint32_t)(2 * v - 1) : (uint32_t)(-2 * (int64_t)v));
}

static void bw_trailing(bw *w) {
    bw_u(w, 1, 1);
    while (w->bits & 7) bw_u(w, 1, 0);
}

// NAL completo (start code + cabeçalho + RBSP com bytes de prevenção). Retorna o tamanho.
static int nal_wrap(uint8_t *dst, int cap, int header, const bw *w) {
    if (w->bits > (int)sizeof w->buf * 8 || cap < 5) return -1;
    int o = 0;
    dst[o++] = 0, dst[o++] = 0, dst[o++] = 0, dst[o++] = 1;
    dst[o++] = (uint8_t)header;
    int zeros = 0;
    for (int i = 0; i < w->bits / 8; i++) {
        const uint8_t c = w->buf[i];
        if (o + 2 > cap) return -1;
        if (zeros >= 2 && c <= 3) {
            dst[o++] = 3;
            zeros = 0;
        }
        dst[o++] = c;
        zeros = c == 0 ? zeros + 1 : 0;
    }
    return o;
}

// ------------------------------------------------------------------ encoder

// Configuração dos cabeçalhos: o mesmo struct gera o SPS/PPS e os parâmetros
// que vão pro driver (que escreve o cabeçalho das fatias): não podem divergir.
typedef struct {
    int profile_idc, constraint, level_idc;
    int w, h, mb_w, mb_h, fps;
    int cabac;
} enc_hdr;

#define LOG2_MAX_FRAME_NUM 16
#define LOG2_MAX_POC_LSB 16

static void write_sps(bw *w, const enc_hdr *c) {
    memset(w, 0, sizeof *w);
    bw_u(w, 8, (uint32_t)c->profile_idc);
    bw_u(w, 8, (uint32_t)c->constraint);
    bw_u(w, 8, (uint32_t)c->level_idc);
    bw_ue(w, 0); // seq_parameter_set_id
    bw_ue(w, LOG2_MAX_FRAME_NUM - 4);
    bw_ue(w, 0); // pic_order_cnt_type 0: o que todo driver aceita
    bw_ue(w, LOG2_MAX_POC_LSB - 4);
    bw_ue(w, 1); // max_num_ref_frames
    bw_u(w, 1, 0);
    bw_ue(w, (uint32_t)c->mb_w - 1);
    bw_ue(w, (uint32_t)c->mb_h - 1);
    bw_u(w, 1, 1); // frame_mbs_only_flag
    bw_u(w, 1, 1); // direct_8x8_inference_flag
    const int crop_r = c->mb_w * 16 - c->w, crop_b = c->mb_h * 16 - c->h;
    bw_u(w, 1, crop_r || crop_b);
    if (crop_r || crop_b) {
        bw_ue(w, 0);
        bw_ue(w, (uint32_t)crop_r / 2);
        bw_ue(w, 0);
        bw_ue(w, (uint32_t)crop_b / 2);
    }
    // VUI: matriz BT.601 de faixa limitada (a conta da nossa conversão),
    // timing pro controle de taxa e "sem reordenação" pra quem decodifica
    // soltar cada quadro na hora
    bw_u(w, 1, 1);
    bw_u(w, 1, 0); // aspect_ratio_info_present_flag
    bw_u(w, 1, 0); // overscan_info_present_flag
    bw_u(w, 1, 1); // video_signal_type_present_flag
    bw_u(w, 3, 5); // video_format: não especificado
    bw_u(w, 1, 0); // video_full_range_flag
    bw_u(w, 1, 1); // colour_description_present_flag
    bw_u(w, 8, 2); // colour_primaries: não especificado
    bw_u(w, 8, 2); // transfer_characteristics: não especificado
    bw_u(w, 8, 6); // matrix_coefficients: BT.601
    bw_u(w, 1, 0); // chroma_loc_info_present_flag
    bw_u(w, 1, 1); // timing_info_present_flag
    bw_u(w, 32, 1);
    bw_u(w, 32, (uint32_t)c->fps * 2);
    bw_u(w, 1, 0); // fixed_frame_rate_flag
    bw_u(w, 1, 0); // nal_hrd_parameters_present_flag
    bw_u(w, 1, 0); // vcl_hrd_parameters_present_flag
    bw_u(w, 1, 0); // pic_struct_present_flag
    bw_u(w, 1, 1); // bitstream_restriction_flag
    bw_u(w, 1, 1); // motion_vectors_over_pic_boundaries_flag
    bw_ue(w, 0);   // max_bytes_per_pic_denom
    bw_ue(w, 0);   // max_bits_per_mb_denom
    bw_ue(w, 15);  // log2_max_mv_length_horizontal
    bw_ue(w, 15);  // log2_max_mv_length_vertical
    bw_ue(w, 0);   // max_num_reorder_frames
    bw_ue(w, 1);   // max_dec_frame_buffering
    bw_trailing(w);
}

static void write_pps(bw *w, const enc_hdr *c) {
    memset(w, 0, sizeof *w);
    bw_ue(w, 0); // pic_parameter_set_id
    bw_ue(w, 0); // seq_parameter_set_id
    bw_u(w, 1, (uint32_t)c->cabac);
    bw_u(w, 1, 0); // bottom_field_pic_order_in_frame_present_flag
    bw_ue(w, 0);   // num_slice_groups_minus1
    bw_ue(w, 0);   // num_ref_idx_l0_default_active_minus1
    bw_ue(w, 0);   // num_ref_idx_l1_default_active_minus1
    bw_u(w, 1, 0); // weighted_pred_flag
    bw_u(w, 2, 0); // weighted_bipred_idc
    bw_se(w, 0);   // pic_init_qp_minus26
    bw_se(w, 0);   // pic_init_qs_minus26
    bw_se(w, 0);   // chroma_qp_index_offset
    bw_u(w, 1, 1); // deblocking_filter_control_present_flag
    bw_u(w, 1, 0); // constrained_intra_pred_flag
    bw_u(w, 1, 0); // redundant_pic_cnt_present_flag
    bw_trailing(w);
}

static void fill_seq(VAEncSequenceParameterBufferH264 *sq, const enc_hdr *c, int bitrate) {
    memset(sq, 0, sizeof *sq);
    sq->seq_parameter_set_id = 0;
    sq->level_idc = (uint8_t)c->level_idc;
    // GOP "infinito": quem decide o IDR somos nós (idr_pic_flag); o driver só
    // usa isso pra planejar a taxa
    sq->intra_period = 32767;
    sq->intra_idr_period = 32767;
    sq->ip_period = 1; // sem B-frames
    sq->bits_per_second = (uint32_t)bitrate;
    sq->max_num_ref_frames = 1;
    sq->picture_width_in_mbs = (uint16_t)c->mb_w;
    sq->picture_height_in_mbs = (uint16_t)c->mb_h;
    sq->seq_fields.bits.chroma_format_idc = 1;
    sq->seq_fields.bits.frame_mbs_only_flag = 1;
    sq->seq_fields.bits.direct_8x8_inference_flag = 1;
    sq->seq_fields.bits.log2_max_frame_num_minus4 = LOG2_MAX_FRAME_NUM - 4;
    sq->seq_fields.bits.pic_order_cnt_type = 0;
    sq->seq_fields.bits.log2_max_pic_order_cnt_lsb_minus4 = LOG2_MAX_POC_LSB - 4;
    const int crop_r = c->mb_w * 16 - c->w, crop_b = c->mb_h * 16 - c->h;
    sq->frame_cropping_flag = crop_r || crop_b;
    sq->frame_crop_right_offset = (uint32_t)crop_r / 2;
    sq->frame_crop_bottom_offset = (uint32_t)crop_b / 2;
    sq->vui_parameters_present_flag = 1;
    sq->vui_fields.bits.timing_info_present_flag = 1;
    sq->vui_fields.bits.bitstream_restriction_flag = 1;
    sq->vui_fields.bits.motion_vectors_over_pic_boundaries_flag = 1;
    sq->vui_fields.bits.log2_max_mv_length_horizontal = 15;
    sq->vui_fields.bits.log2_max_mv_length_vertical = 15;
    sq->num_units_in_tick = 1;
    sq->time_scale = (uint32_t)c->fps * 2;
}

static void fill_pic_fields(VAEncPictureParameterBufferH264 *pp, const enc_hdr *c) {
    pp->pic_parameter_set_id = 0;
    pp->seq_parameter_set_id = 0;
    pp->pic_init_qp = 26;
    pp->num_ref_idx_l0_active_minus1 = 0;
    pp->num_ref_idx_l1_active_minus1 = 0;
    pp->pic_fields.bits.entropy_coding_mode_flag = (uint32_t)c->cabac;
    pp->pic_fields.bits.deblocking_filter_control_present_flag = 1;
}

// Menor nível que comporta o tamanho, a taxa de quadros e o bitrate (tabela A-1)
static int pick_level(int mb_w, int mb_h, int fps, int bitrate) {
    static const struct {
        int level, mbps, fs, kbps;
    } t[] = {{30, 40500, 1620, 10000},     {31, 108000, 3600, 14000},    {32, 216000, 5120, 20000},    {40, 245760, 8192, 20000},
             {41, 245760, 8192, 50000},    {42, 522240, 8704, 50000},    {50, 589824, 22080, 135000},  {51, 983040, 36864, 240000},
             {52, 2073600, 36864, 240000}, {60, 4177920, 139264, 240000}, {61, 8355840, 139264, 480000}, {62, 16711680, 139264, 800000}};
    const long fs = (long)mb_w * mb_h, mbps = fs * fps, kbps = bitrate / 1000;
    for (size_t i = 0; i < sizeof t / sizeof t[0]; i++)
        if (fs <= t[i].fs && mbps <= t[i].mbps && kbps <= t[i].kbps && (long)mb_w * mb_w <= 8L * t[i].fs && (long)mb_h * mb_h <= 8L * t[i].fs) return t[i].level;
    return 62;
}

static void enc_hdr_init(enc_hdr *c, int w, int h, int fps, int bitrate, int main_profile) {
    memset(c, 0, sizeof *c);
    c->w = w;
    c->h = h;
    c->mb_w = (w + 15) / 16;
    c->mb_h = (h + 15) / 16;
    c->fps = fps;
    c->cabac = main_profile;
    // Main com CABAC (~10-20% menos bits) ou Constrained Baseline
    c->profile_idc = main_profile ? 77 : 66;
    c->constraint = main_profile ? 0 : 0xC0; // CB: constraint_set0 e set1
    c->level_idc = pick_level(c->mb_w, c->mb_h, fps, bitrate);
}

// O teto da taxa vale em meio segundo (o mesmo dos outros encoders do app):
// o IDR (bem maior que um P) sai nítido e a taxa não passa do teto por muito
// tempo.

struct vaenc {
    va_dev dev;
    char name[48];
    VAProfile profile;
    VAEntrypoint ep;
    VAConfigID cfg;
    VAContextID ctx;
    VASurfaceID surf[3]; // entrada + 2 reconstruídos (atual e referência)
    int nsurf;
    VABufferID coded;
    int w, h, aw, ah, fps, bitrate, rc_mode, packed, no_packed, rc_dirty;
    enc_hdr hdr;
    uint32_t frames, since_idr;
    int idr_id, cur;
    uint8_t *nv12; // referência do autoteste (aw x ah)
    int shared;    // no dispositivo compartilhado com o conversor (vapp): aceita as superfícies dele
    uint8_t *out;
    size_t out_cap;
    VAImage up;
    int no_derive;
};

static void enc_teardown(vaenc *e) {
    VADisplay dpy = e->dev.dpy;
    if (e->up.image_id != VA_INVALID_ID) va.DestroyImage(dpy, e->up.image_id);
    e->up.image_id = VA_INVALID_ID;
    if (e->coded != VA_INVALID_ID) va.DestroyBuffer(dpy, e->coded);
    e->coded = VA_INVALID_ID;
    if (e->ctx != VA_INVALID_ID) va.DestroyContext(dpy, e->ctx);
    e->ctx = VA_INVALID_ID;
    if (e->nsurf) va.DestroySurfaces(dpy, e->surf, e->nsurf);
    e->nsurf = 0;
    if (e->cfg != VA_INVALID_ID) va.DestroyConfig(dpy, e->cfg);
    e->cfg = VA_INVALID_ID;
    e->no_derive = 0;
}

static void shared_release(void);

void vaenc_close(vaenc *e) {
    if (!e) return;
    if (e->dev.dpy) enc_teardown(e);
    if (e->shared) {
        shared_release();
        e->dev.dpy = NULL;
        e->dev.fd = -1;
    } else
        va_close_dev(&e->dev);
    free(e->nv12);
    free(e->out);
    free(e);
}

static int enc_check(VADisplay dpy, char *why, int whylen) {
    const VAProfile profs[] = {VAProfileH264ConstrainedBaseline, VAProfileH264Main};
    for (int i = 0; i < 2; i++)
        if (va_has(dpy, profs[i], VAEntrypointEncSlice) || va_has(dpy, profs[i], VAEntrypointEncSliceLP)) return 1;
    snprintf(why, whylen, "o driver não codifica H.264");
    return 0;
}

static const char *va_err_str(VAStatus st) {
    return va.ErrorStr ? va.ErrorStr(st) : "?";
}

// Configuração + superfícies + contexto pra um perfil/entrypoint. 0 = ok.
static int enc_setup(vaenc *e, VAProfile prof, VAEntrypoint ep, char *why, int whylen) {
    VADisplay dpy = e->dev.dpy;
    VAConfigAttrib q[5] = {{VAConfigAttribRTFormat, 0}, {VAConfigAttribRateControl, 0}, {VAConfigAttribEncPackedHeaders, 0},
                           {VAConfigAttribMaxPictureWidth, 0}, {VAConfigAttribMaxPictureHeight, 0}};
    if (va.GetConfigAttributes(dpy, prof, ep, q, 5) != VA_STATUS_SUCCESS) {
        snprintf(why, whylen, "atributos do encoder indisponíveis");
        return -1;
    }
    if (q[0].value == VA_ATTRIB_NOT_SUPPORTED || !(q[0].value & VA_RT_FORMAT_YUV420)) {
        snprintf(why, whylen, "encoder sem YUV 4:2:0");
        return -1;
    }
    // CBR primeiro (o mais testado em todo driver; sem bits de enchimento,
    // tela parada continua barata), VBR se não tiver
    const uint32_t rc = q[1].value == VA_ATTRIB_NOT_SUPPORTED ? 0 : q[1].value;
    e->rc_mode = rc & VA_RC_CBR ? VA_RC_CBR : rc & VA_RC_VBR ? VA_RC_VBR : 0;
    if (!e->rc_mode) {
        snprintf(why, whylen, "encoder sem controle de taxa CBR/VBR");
        return -1;
    }
    const uint32_t ph = q[2].value == VA_ATTRIB_NOT_SUPPORTED ? 0 : q[2].value;
    e->packed = ph & VA_ENC_PACKED_HEADER_SEQUENCE ? ph & (VA_ENC_PACKED_HEADER_SEQUENCE | VA_ENC_PACKED_HEADER_PICTURE) : 0;
    if (e->no_packed) e->packed = 0;
    if ((q[3].value != VA_ATTRIB_NOT_SUPPORTED && q[3].value && (uint32_t)e->w > q[3].value) ||
        (q[4].value != VA_ATTRIB_NOT_SUPPORTED && q[4].value && (uint32_t)e->h > q[4].value)) {
        snprintf(why, whylen, "resolução %dx%d acima do máximo do encoder (%ux%u)", e->w, e->h, q[3].value, q[4].value);
        return -1;
    }
    VAConfigAttrib a[3];
    int na = 0;
    a[na].type = VAConfigAttribRTFormat, a[na++].value = VA_RT_FORMAT_YUV420;
    a[na].type = VAConfigAttribRateControl, a[na++].value = (uint32_t)e->rc_mode;
    if (q[2].value != VA_ATTRIB_NOT_SUPPORTED) a[na].type = VAConfigAttribEncPackedHeaders, a[na++].value = (uint32_t)e->packed;
    VAStatus st = va.CreateConfig(dpy, prof, ep, a, na, &e->cfg);
    if (st != VA_STATUS_SUCCESS) {
        e->cfg = VA_INVALID_ID;
        snprintf(why, whylen, "vaCreateConfig: %s", va_err_str(st));
        return -1;
    }
    st = va.CreateSurfaces(dpy, VA_RT_FORMAT_YUV420, (unsigned)e->aw, (unsigned)e->ah, e->surf, 3, NULL, 0);
    if (st != VA_STATUS_SUCCESS) {
        snprintf(why, whylen, "vaCreateSurfaces: %s", va_err_str(st));
        return -1;
    }
    e->nsurf = 3;
    st = va.CreateContext(dpy, e->cfg, e->aw, e->ah, VA_PROGRESSIVE, e->surf, 3, &e->ctx);
    if (st != VA_STATUS_SUCCESS) {
        e->ctx = VA_INVALID_ID;
        snprintf(why, whylen, "vaCreateContext: %s", va_err_str(st));
        return -1;
    }
    // saída: no pior caso um IDR do tamanho do quadro cru
    const unsigned coded_size = (unsigned)((size_t)e->aw * e->ah * 3 / 2 + 256 * 1024);
    st = va.CreateBuffer(dpy, e->ctx, VAEncCodedBufferType, coded_size, 1, NULL, &e->coded);
    if (st != VA_STATUS_SUCCESS) {
        e->coded = VA_INVALID_ID;
        snprintf(why, whylen, "buffer de saída: %s", va_err_str(st));
        return -1;
    }
    e->profile = prof;
    e->ep = ep;
    enc_hdr_init(&e->hdr, e->w, e->h, e->fps, e->bitrate, prof != VAProfileH264ConstrainedBaseline);
    e->frames = 0;
    e->since_idr = 0;
    e->cur = 0;
    e->rc_dirty = 1;
    return 0;
}

// BGRX/RGBX/I420 → NV12 (hwenc_to_nv12, hwenc.c) direto em `y`/`uv` e a
// borda repetida até aw x ah (o encoder trabalha em macroblocos de 16).

// Y/U/V de um pixel/bloco da fonte (a mesma conta do hwenc_to_nv12).
static uint8_t y_of(const uint8_t *p, int ri, int bi) {
    const int y = ((66 * p[ri] + 129 * p[1] + 25 * p[bi] + 128) >> 8) + 16;
    return (uint8_t)(y > 255 ? 255 : y);
}

static void uv_of(const uint8_t *a, const uint8_t *b, int ri, int bi, uint8_t *u, uint8_t *v) {
    const int r = (a[ri] + a[4 + ri] + b[ri] + b[4 + ri] + 2) >> 2;
    const int g = (a[1] + a[5] + b[1] + b[5] + 2) >> 2;
    const int bb = (a[bi] + a[4 + bi] + b[bi] + b[4 + bi] + 2) >> 2;
    const int uu = ((-38 * r - 74 * g + 112 * bb + 128) >> 8) + 128;
    const int vv = ((112 * r - 94 * g - 18 * bb + 128) >> 8) + 128;
    *u = (uint8_t)(uu < 0 ? 0 : uu > 255 ? 255 : uu);
    *v = (uint8_t)(vv < 0 ? 0 : vv > 255 ? 255 : vv);
}

// Borda à direita de um par de linhas (a partir dos pixels da fonte: a
// memória do driver pode ser lenta pra ler de volta).
static void pad_right(const uint8_t *r0, const uint8_t *r1, int format, int w, int aw, uint8_t *y0, uint8_t *y1, uint8_t *uvr) {
    const int ri = format == HWENC_RGBX ? 0 : 2, bi = format == HWENC_RGBX ? 2 : 0;
    memset(y0 + w, y_of(r0 + (size_t)(w - 1) * 4, ri, bi), (size_t)(aw - w));
    memset(y1 + w, y_of(r1 + (size_t)(w - 1) * 4, ri, bi), (size_t)(aw - w));
    uint8_t u, v;
    uv_of(r0 + (size_t)(w - 2) * 4, r1 + (size_t)(w - 2) * 4, ri, bi, &u, &v);
    for (int x = w; x < aw; x += 2) {
        uvr[x] = u;
        uvr[x + 1] = v;
    }
}

// I420 (a câmera): copia e repete a última coluna e a última linha no NV12.
static void fill_nv12_i420(const uint8_t *img, int w, int h, int aw, int ah, uint8_t *y, int ys, uint8_t *uv, int uvs) {
    hwenc_to_nv12(img, w, w, h, HWENC_I420, y, ys, uv, uvs);
    if (aw > w)
        for (int r = 0; r < h; r++) {
            uint8_t *row = y + (size_t)r * ys;
            memset(row + w, row[w - 1], (size_t)(aw - w));
            if ((r & 1) == 0) {
                uint8_t *c = uv + (size_t)(r / 2) * uvs;
                for (int x = w; x < aw; x += 2) {
                    c[x] = c[w - 2];
                    c[x + 1] = c[w - 1];
                }
            }
        }
    for (int r = h; r < ah; r++) {
        memcpy(y + (size_t)r * ys, y + (size_t)(h - 1) * ys, (size_t)aw);
        if ((r & 1) == 0) memcpy(uv + (size_t)(r / 2) * uvs, uv + (size_t)(h / 2 - 1) * uvs, (size_t)aw);
    }
}

static void fill_nv12(const uint8_t *pixels, int stride, int format, int w, int h, int aw, int ah, uint8_t *y, int ys, uint8_t *uv, int uvs) {
    if (format == HWENC_I420) {
        fill_nv12_i420(pixels, w, h, aw, ah, y, ys, uv, uvs);
        return;
    }
    hwenc_to_nv12(pixels, stride, w, h, format, y, ys, uv, uvs);
    if (aw > w)
        for (int r = 0; r < h; r += 2)
            pad_right(pixels + (size_t)r * stride, pixels + (size_t)(r + 1) * stride, format, w, aw, y + (size_t)r * ys, y + (size_t)(r + 1) * ys, uv + (size_t)(r / 2) * uvs);
    // embaixo: as duas últimas linhas da fonte de novo (sem ler a memória do driver)
    const uint8_t *last = pixels + (size_t)(h - 2) * stride;
    for (int r = h; r + 1 < ah; r += 2) {
        hwenc_to_nv12(last, stride, w, 2, format, y + (size_t)r * ys, ys, uv + (size_t)(r / 2) * uvs, uvs);
        if (aw > w) pad_right(last, last + stride, format, w, aw, y + (size_t)r * ys, y + (size_t)(r + 1) * ys, uv + (size_t)(r / 2) * uvs);
    }
}

static int upload(vaenc *e, const uint8_t *pixels, int stride, int format) {
    VADisplay dpy = e->dev.dpy;
    const VASurfaceID surf = e->surf[0];
    VAImage img;
    int derived = 0;
    if (!e->no_derive) {
        if (va.DeriveImage(dpy, surf, &img) == VA_STATUS_SUCCESS) {
            if (img.format.fourcc == VA_FOURCC_NV12 && img.width >= (unsigned)e->aw && img.height >= (unsigned)e->ah) derived = 1;
            else va.DestroyImage(dpy, img.image_id);
        }
        if (!derived) e->no_derive = 1;
    }
    if (!derived) {
        if (e->up.image_id == VA_INVALID_ID) {
            VAImageFormat f;
            memset(&f, 0, sizeof f);
            f.fourcc = VA_FOURCC_NV12;
            f.byte_order = VA_LSB_FIRST;
            f.bits_per_pixel = 12;
            if (va.CreateImage(dpy, &f, e->aw, e->ah, &e->up) != VA_STATUS_SUCCESS) {
                e->up.image_id = VA_INVALID_ID;
                return -1;
            }
        }
        img = e->up;
    }
    void *ptr = NULL;
    int rc = -1;
    if (va.MapBuffer(dpy, img.buf, &ptr) == VA_STATUS_SUCCESS) {
        uint8_t *base = ptr;
        fill_nv12(pixels, stride, format, e->w, e->h, e->aw, e->ah, base + img.offsets[0], (int)img.pitches[0], base + img.offsets[1], (int)img.pitches[1]);
        va.UnmapBuffer(dpy, img.buf);
        rc = 0;
    }
    if (derived) va.DestroyImage(dpy, img.image_id);
    else if (rc == 0 && va.PutImage(dpy, surf, img.image_id, 0, 0, (unsigned)e->aw, (unsigned)e->ah, 0, 0, (unsigned)e->aw, (unsigned)e->ah) != VA_STATUS_SUCCESS)
        rc = -1;
    return rc;
}

static int misc_buffer(vaenc *e, VAEncMiscParameterType type, const void *data, size_t size, VABufferID *id) {
    uint8_t buf[sizeof(VAEncMiscParameterBuffer) + 128];
    if (size > 128) return -1;
    memset(buf, 0, sizeof buf);
    VAEncMiscParameterBuffer *m = (VAEncMiscParameterBuffer *)buf;
    m->type = type;
    memcpy(m->data, data, size);
    return va.CreateBuffer(e->dev.dpy, e->ctx, VAEncMiscParameterBufferType, (unsigned)(sizeof *m + size), 1, buf, id) == VA_STATUS_SUCCESS ? 0 : -1;
}

static int packed_buffers(vaenc *e, int type, const uint8_t *data, int bytes, VABufferID *ids) {
    VAEncPackedHeaderParameterBuffer ph;
    memset(&ph, 0, sizeof ph);
    ph.type = (uint32_t)type;
    ph.bit_length = (uint32_t)bytes * 8;
    ph.has_emulation_bytes = 1;
    if (va.CreateBuffer(e->dev.dpy, e->ctx, VAEncPackedHeaderParameterBufferType, sizeof ph, 1, &ph, &ids[0]) != VA_STATUS_SUCCESS) return -1;
    if (va.CreateBuffer(e->dev.dpy, e->ctx, VAEncPackedHeaderDataBufferType, (unsigned)bytes, 1, (void *)data, &ids[1]) != VA_STATUS_SUCCESS) {
        va.DestroyBuffer(e->dev.dpy, ids[0]);
        return -1;
    }
    return 0;
}

static int encode_from(vaenc *e, VASurfaceID in, int force_idr, const uint8_t **out, int *out_len, int *is_idr);

int vaenc_encode(vaenc *e, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr) {
    if (upload(e, pixels, stride, format) < 0) return -1;
    return encode_from(e, e->surf[0], force_idr, out, out_len, is_idr);
}

// Codifica a partir de uma superfície NV12 (aw x ah) que já está na placa:
// a nossa de entrada (vaenc_encode) ou uma do conversor (vaenc_encode_surface).
static int encode_from(vaenc *e, VASurfaceID in, int force_idr, const uint8_t **out, int *out_len, int *is_idr) {
    VADisplay dpy = e->dev.dpy;
    const int idr = force_idr || e->frames == 0;
    if (idr) {
        e->since_idr = 0;
        e->idr_id = (e->idr_id + 1) & 0xffff; // dois IDRs seguidos não podem ter o mesmo idr_pic_id
    }
    const VASurfaceID rec = e->surf[1 + e->cur], ref = e->surf[1 + (e->cur ^ 1)];
    const int frame_num = (int)(e->since_idr % (1u << LOG2_MAX_FRAME_NUM));
    const int poc = (int)(2 * e->since_idr);
    VAPictureH264 refpic; // o quadro anterior (só nos P)
    memset(&refpic, 0, sizeof refpic);
    refpic.picture_id = ref;
    refpic.frame_idx = (uint32_t)((e->since_idr - 1) % (1u << LOG2_MAX_FRAME_NUM));
    refpic.flags = VA_PICTURE_H264_SHORT_TERM_REFERENCE;
    refpic.TopFieldOrderCnt = poc - 2;
    refpic.BottomFieldOrderCnt = poc - 2;

    VABufferID ids[16];
    int n = 0, ok = 1;
    if (idr) {
        VAEncSequenceParameterBufferH264 sq;
        fill_seq(&sq, &e->hdr, e->bitrate);
        ok = va.CreateBuffer(dpy, e->ctx, VAEncSequenceParameterBufferType, sizeof sq, 1, &sq, &ids[n]) == VA_STATUS_SUCCESS && ++n;
        if (ok && e->packed) {
            // SPS e PPS nossos; se o driver só aceita o de sequência, os dois vão nele
            uint8_t hb[512];
            bw w;
            write_sps(&w, &e->hdr);
            int len = nal_wrap(hb, sizeof hb, 0x67, &w);
            write_pps(&w, &e->hdr);
            int plen = len > 0 ? nal_wrap(hb + len, (int)sizeof hb - len, 0x68, &w) : -1;
            if (len < 0 || plen < 0) ok = 0;
            else if (e->packed & VA_ENC_PACKED_HEADER_PICTURE) {
                ok = packed_buffers(e, VAEncPackedHeaderSequence, hb, len, &ids[n]) == 0 && (n += 2);
                ok = ok && packed_buffers(e, VAEncPackedHeaderPicture, hb + len, plen, &ids[n]) == 0 && (n += 2);
            } else
                ok = packed_buffers(e, VAEncPackedHeaderSequence, hb, len + plen, &ids[n]) == 0 && (n += 2);
        }
    }
    if (ok && (idr || e->rc_dirty)) {
        VAEncMiscParameterRateControl rc;
        memset(&rc, 0, sizeof rc);
        rc.bits_per_second = (uint32_t)e->bitrate;
        rc.target_percentage = 100;
        rc.window_size = 1000;
        rc.rc_flags.bits.disable_frame_skip = 1;   // pular quadro é decisão de quem chama
        rc.rc_flags.bits.disable_bit_stuffing = 1; // tela parada não vira enchimento
        VAEncMiscParameterHRD hrd;
        memset(&hrd, 0, sizeof hrd);
        hrd.buffer_size = (uint32_t)(e->bitrate / 2);
        hrd.initial_buffer_fullness = hrd.buffer_size;
        VAEncMiscParameterFrameRate fr;
        memset(&fr, 0, sizeof fr);
        fr.framerate = (1u << 16) | (uint32_t)e->fps;
        ok = misc_buffer(e, VAEncMiscParameterTypeRateControl, &rc, sizeof rc, &ids[n]) == 0 && ++n;
        ok = ok && misc_buffer(e, VAEncMiscParameterTypeHRD, &hrd, sizeof hrd, &ids[n]) == 0 && ++n;
        ok = ok && misc_buffer(e, VAEncMiscParameterTypeFrameRate, &fr, sizeof fr, &ids[n]) == 0 && ++n;
        if (ok) e->rc_dirty = 0;
    }
    if (ok) {
        VAEncPictureParameterBufferH264 pp;
        memset(&pp, 0, sizeof pp);
        pp.CurrPic.picture_id = rec;
        pp.CurrPic.frame_idx = (uint32_t)frame_num;
        pp.CurrPic.TopFieldOrderCnt = poc;
        pp.CurrPic.BottomFieldOrderCnt = poc;
        for (int i = 0; i < 16; i++) va_pic_invalid(&pp.ReferenceFrames[i]);
        if (!idr) pp.ReferenceFrames[0] = refpic;
        pp.coded_buf = e->coded;
        pp.frame_num = (uint16_t)frame_num;
        fill_pic_fields(&pp, &e->hdr);
        pp.pic_fields.bits.idr_pic_flag = (uint32_t)idr;
        pp.pic_fields.bits.reference_pic_flag = 1;
        ok = va.CreateBuffer(dpy, e->ctx, VAEncPictureParameterBufferType, sizeof pp, 1, &pp, &ids[n]) == VA_STATUS_SUCCESS && ++n;
    }
    if (ok) {
        VAEncSliceParameterBufferH264 sp;
        memset(&sp, 0, sizeof sp);
        sp.macroblock_address = 0;
        sp.num_macroblocks = (uint32_t)(e->hdr.mb_w * e->hdr.mb_h);
        sp.macroblock_info = VA_INVALID_ID;
        sp.slice_type = idr ? SL_I : SL_P;
        sp.pic_parameter_set_id = 0;
        sp.idr_pic_id = (uint16_t)e->idr_id;
        sp.pic_order_cnt_lsb = (uint16_t)(poc % (1 << LOG2_MAX_POC_LSB));
        sp.num_ref_idx_active_override_flag = 0;
        sp.num_ref_idx_l0_active_minus1 = 0;
        for (int i = 0; i < 32; i++) {
            va_pic_invalid(&sp.RefPicList0[i]);
            va_pic_invalid(&sp.RefPicList1[i]);
        }
        if (!idr) sp.RefPicList0[0] = refpic;
        sp.cabac_init_idc = 0;
        sp.slice_qp_delta = 0;
        sp.disable_deblocking_filter_idc = 0;
        ok = va.CreateBuffer(dpy, e->ctx, VAEncSliceParameterBufferType, sizeof sp, 1, &sp, &ids[n]) == VA_STATUS_SUCCESS && ++n;
    }
    int rc = -1;
    if (ok && va.BeginPicture(dpy, e->ctx, in) == VA_STATUS_SUCCESS) {
        ok = va.RenderPicture(dpy, e->ctx, ids, n) == VA_STATUS_SUCCESS;
        ok = va.EndPicture(dpy, e->ctx) == VA_STATUS_SUCCESS && ok;
        if (ok && va.SyncSurface(dpy, in) == VA_STATUS_SUCCESS) {
            VACodedBufferSegment *seg = NULL;
            if (va.MapBuffer(dpy, e->coded, (void **)&seg) == VA_STATUS_SUCCESS) {
                size_t total = 0;
                int overflow = 0;
                for (VACodedBufferSegment *s = seg; s; s = s->next) {
                    total += s->size;
                    if (s->status & VA_CODED_BUF_STATUS_SLICE_OVERFLOW_MASK) overflow = 1;
                }
                if (total > e->out_cap) {
                    free(e->out);
                    e->out = malloc(total);
                    e->out_cap = e->out ? total : 0;
                }
                if (e->out && !overflow && total > 0) {
                    size_t o = 0;
                    for (VACodedBufferSegment *s = seg; s; s = s->next) {
                        memcpy(e->out + o, s->buf, s->size);
                        o += s->size;
                    }
                    *out = e->out;
                    *out_len = (int)total;
                    *is_idr = idr;
                    rc = 0;
                }
                va.UnmapBuffer(dpy, e->coded);
            }
        }
    }
    for (int i = 0; i < n; i++) va.DestroyBuffer(dpy, ids[i]);
    if (rc < 0) {
        e->frames = 0; // a referência pode ter ficado ruim: o próximo é IDR
        return -1;
    }
    e->cur ^= 1;
    e->since_idr++;
    e->frames++;
    return 0;
}

void vaenc_set_bitrate(vaenc *e, int bitrate) {
    if (bitrate <= 0 || bitrate == e->bitrate) return;
    e->bitrate = bitrate;
    e->rc_dirty = 1; // vai junto com o próximo quadro
}

const char *vaenc_name(vaenc *e) {
    return e->name;
}

// ---------------------------------------------------------------- autoteste

// Degradê + "texto" (traços finos e contrastados) andando 6 pixels por quadro:
// pega erro de cor, de referência (P) e de borda/corte.
static void synth_frame(uint8_t *img, int w, int h, int f) {
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            uint8_t *p = img + ((size_t)y * w + x) * 4;
            int r = x * 255 / w, g = y * 255 / h, b = 255 - (x + y) * 255 / (w + h);
            if (x >= w / 8 && x < w - w / 8 && y >= h / 4 && y < h - h / 4) {
                const int xx = x + 6 * f, cx = xx % 8, cy = y % 16;
                const int glyph = ((xx / 8) * 7 + (y / 16) * 13) % 3 != 0;
                const int stroke = cy >= 2 && cy < 14 && (cx == 1 || cy == 3 || (cx == cy / 2 && cy < 12));
                r = g = b = glyph && stroke ? 30 : 235;
                if (glyph && stroke && (xx / 8) % 5 == 0) r = 220, g = 40, b = 40; // umas letras vermelhas
            }
            p[0] = (uint8_t)b, p[1] = (uint8_t)g, p[2] = (uint8_t)r, p[3] = 255;
        }
    }
}

static double psnr_of(double sse, double n) {
    return sse <= 0 ? 99.0 : 10.0 * log10(255.0 * 255.0 * n / sse);
}

// Tipos de NAL presentes no Annex B (bit t = tipo t)
static uint32_t nal_types(const uint8_t *d, int n) {
    uint32_t m = 0;
    for (int i = 0; i + 3 < n; i++)
        if (d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1) {
            m |= 1u << (d[i + 3] & 0x1f);
            i += 2;
        }
    return m;
}

static hwva_dec_ops g_dec_ops;
static pthread_mutex_t g_dec_lock = PTHREAD_MUTEX_INITIALIZER;

void hwva_set_dec_ops(const hwva_dec_ops *ops) {
    pthread_mutex_lock(&g_dec_lock);
    if (ops) g_dec_ops = *ops;
    else memset(&g_dec_ops, 0, sizeof g_dec_ops);
    pthread_mutex_unlock(&g_dec_lock);
}

static int selftest(vaenc *e, char *why, int whylen) {
    pthread_mutex_lock(&g_dec_lock);
    const hwva_dec_ops ops = g_dec_ops;
    pthread_mutex_unlock(&g_dec_lock);
    void *dec = ops.open ? ops.open() : NULL;
    uint8_t *img = malloc((size_t)e->w * e->h * 4);
    int rc = img ? 0 : -1;
    if (rc < 0) snprintf(why, whylen, "autoteste: sem memória");
    for (int f = 0; f < 3 && rc == 0; f++) {
        synth_frame(img, e->w, e->h, f);
        const uint8_t *bits = NULL;
        int len = 0, idr = 0;
        if (vaenc_encode(e, img, e->w * 4, HWENC_BGRX, f == 0, &bits, &len, &idr) < 0) {
            snprintf(why, whylen, "autoteste falhou: o driver não codificou o quadro %d", f);
            rc = -1;
            break;
        }
        // referência: o mesmo quadro convertido aqui (o encoder converteu direto na memória do driver)
        fill_nv12(img, e->w * 4, HWENC_BGRX, e->w, e->h, e->aw, e->ah, e->nv12, e->aw, e->nv12 + (size_t)e->aw * e->ah, e->aw);
        const uint32_t types = nal_types(bits, len);
        const uint32_t want = f == 0 ? (1u << 7 | 1u << 8 | 1u << 5) : 1u << 1;
        if (idr != (f == 0) || (types & want) != want || (f > 0 && (types & (1u << 5)))) {
            snprintf(why, whylen, "autoteste falhou: quadro %d com NALs inesperados (0x%x)", f, types);
            rc = -1;
            break;
        }
        if (!dec) continue; // sem decodificador: só os NALs
        const uint8_t *py = NULL, *pu = NULL, *pv = NULL;
        int ys = 0, uvs = 0, dw = 0, dh = 0;
        if (ops.decode(dec, bits, len, &py, &pu, &pv, &ys, &uvs, &dw, &dh) != 0 || !py || !pu || !pv) {
            snprintf(why, whylen, "autoteste falhou: o quadro %d não decodificou", f);
            rc = -1;
            break;
        }
        if (dw != e->w || dh != e->h) {
            snprintf(why, whylen, "autoteste falhou: saiu %dx%d em vez de %dx%d", dw, dh, e->w, e->h);
            rc = -1;
            break;
        }
        double sy = 0, sc = 0;
        const uint8_t *uv = e->nv12 + (size_t)e->aw * e->ah;
        for (int y = 0; y < e->h; y++)
            for (int x = 0; x < e->w; x++) {
                const double dd = (double)py[(size_t)y * ys + x] - e->nv12[(size_t)y * e->aw + x];
                sy += dd * dd;
            }
        for (int y = 0; y < e->h / 2; y++)
            for (int x = 0; x < e->w / 2; x++) {
                const double du = (double)pu[(size_t)y * uvs + x] - uv[(size_t)y * e->aw + 2 * x];
                const double dv = (double)pv[(size_t)y * uvs + x] - uv[(size_t)y * e->aw + 2 * x + 1];
                sc += du * du + dv * dv;
            }
        const double psy = psnr_of(sy, (double)e->w * e->h), psc = psnr_of(sc, (double)e->w * e->h / 2);
        hwenc_logf("VA-API autoteste: quadro %d, %d bytes, Y %.1f dB, UV %.1f dB", f, len, psy, psc);
        if (psy < 30 || psc < 30) {
            snprintf(why, whylen, "autoteste falhou: quadro %d com Y %.1f dB / UV %.1f dB (mínimo 30)", f, psy, psc);
            rc = -1;
        }
    }
    free(img);
    if (dec) ops.close(dec);
    return rc;
}

vaenc *vaenc_open(int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen) {
    (void)screen_mode; // o VA-API não tem um ajuste genérico pra "conteúdo de tela"
    if (width < 16 || height < 16 || width % 2 || height % 2 || width > 8192 || height > 8192) {
        set_err(err, errlen, "VA-API: tamanho inválido%s", "");
        return NULL;
    }
    vaenc *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->cfg = VA_INVALID_ID;
    e->ctx = VA_INVALID_ID;
    e->coded = VA_INVALID_ID;
    e->up.image_id = VA_INVALID_ID;
    e->w = width;
    e->h = height;
    e->aw = (width + 15) & ~15;
    e->ah = (height + 15) & ~15;
    e->fps = fps < 1 ? 30 : fps > 240 ? 240 : fps;
    e->nv12 = malloc((size_t)e->aw * e->ah * 3 / 2);
    if (!e->nv12) {
        vaenc_close(e);
        return NULL;
    }
    char why[200] = "";
    // com o conversor da captura aberto (vapp), o encoder fica no mesmo
    // dispositivo: as superfícies NV12 dele entram direto, sem cópia
    if (shared_try(&e->dev)) {
        e->shared = 1;
    } else if (va_open_dev(&e->dev, enc_check, why, sizeof why) < 0) {
        e->dev.fd = -1;
        set_err(err, errlen, "VA-API: %s", why);
        vaenc_close(e);
        return NULL;
    }
    const char *vendor = va.QueryVendorString(e->dev.dpy);
    const char *vs = vendor_short(vendor);
    if (vs) snprintf(e->name, sizeof e->name, "VA-API (%s)", vs);
    else snprintf(e->name, sizeof e->name, "VA-API (%.30s)", vendor ? vendor : "?");

    // autoteste com folga de bitrate: o que interessa é se a imagem sai certa
    const int real = bitrate > 0 ? bitrate : 2000000;
    int64_t generous = (int64_t)width * height * e->fps / 3;
    if (generous > 50000000) generous = 50000000;
    const int test_rate = real > generous ? real : (int)generous;
    const struct {
        VAProfile prof;
        VAEntrypoint ep;
    } cands[] = {{VAProfileH264ConstrainedBaseline, VAEntrypointEncSlice},
                 {VAProfileH264ConstrainedBaseline, VAEntrypointEncSliceLP},
                 {VAProfileH264Main, VAEntrypointEncSlice},
                 {VAProfileH264Main, VAEntrypointEncSliceLP}};
    snprintf(why, sizeof why, "nenhum perfil H.264 Main/Constrained Baseline com encoder");
    for (size_t i = 0; i < sizeof cands / sizeof cands[0]; i++) {
        if (!va_has(e->dev.dpy, cands[i].prof, cands[i].ep)) continue;
        // com os nossos SPS/PPS e, se não passar no autoteste, com os do driver
        for (int attempt = 0; attempt < 2; attempt++) {
            e->no_packed = attempt;
            e->bitrate = test_rate;
            if (enc_setup(e, cands[i].prof, cands[i].ep, why, sizeof why) == 0 && selftest(e, why, sizeof why) == 0) {
                e->bitrate = real;
                e->rc_dirty = 1;
                e->frames = 0; // o primeiro quadro de verdade é IDR
                hwenc_logf("%s: %s, %s, %s, cabeçalhos %s", e->name, vendor ? vendor : "?",
                            cands[i].prof == VAProfileH264Main ? "Main" : "Constrained Baseline", cands[i].ep == VAEntrypointEncSliceLP ? "LP" : "normal",
                            e->packed ? "nossos" : "do driver");
                return e;
            }
            const int had_packed = e->packed;
            enc_teardown(e);
            if (!had_packed) break; // sem cabeçalhos nossos não há o que variar
        }
    }
    set_err(err, errlen, "VA-API: %s", why);
    vaenc_close(e);
    return NULL;
}

// ------------------------------------------------- teste dos cabeçalhos

#define T_CHECK(cond, ...)                                             \
    do {                                                               \
        if (!(cond)) {                                                 \
            if (err && errlen > 0) snprintf(err, errlen, __VA_ARGS__); \
            return -1;                                                 \
        }                                                              \
    } while (0)

// Acha o primeiro NAL em buf e devolve o RBSP (sem start code nem prevenção)
static int first_nal_rbsp(const uint8_t *buf, int len, uint8_t *rbsp) {
    const uint8_t *end = buf + len, *p = find_sc(buf, end);
    if (p >= end) return -1;
    const uint8_t *nal = p + 3, *q = find_sc(nal, end);
    return unescape(nal, (int)(q - nal), rbsp);
}

int hwva_test_headers(char *err, int errlen) {
    // Exp-Golomb ida e volta
    {
        bw w;
        memset(&w, 0, sizeof w);
        static const uint32_t ues[] = {0, 1, 2, 3, 7, 8, 254, 255, 256, 1000, 65535, 65536, 1u << 20};
        static const int32_t ses[] = {0, 1, -1, 2, -2, 63, -64, 1000, -1000, 32767, -32768};
        for (size_t i = 0; i < sizeof ues / sizeof ues[0]; i++) bw_ue(&w, ues[i]);
        for (size_t i = 0; i < sizeof ses / sizeof ses[0]; i++) bw_se(&w, ses[i]);
        bw_u(&w, 32, 0xdeadbeef);
        br b = {w.buf, (w.bits + 7) / 8, 0, 0};
        for (size_t i = 0; i < sizeof ues / sizeof ues[0]; i++) T_CHECK(br_ue(&b) == ues[i], "ue(%u) não voltou igual", ues[i]);
        for (size_t i = 0; i < sizeof ses / sizeof ses[0]; i++) T_CHECK(br_se(&b) == ses[i], "se(%d) não voltou igual", ses[i]);
        T_CHECK(br_u(&b, 32) == 0xdeadbeef && !b.err, "u(32) não voltou igual");
    }
    // bytes de prevenção: 00 00 0x (x <= 3) no payload ganha um 03; unescape desfaz
    {
        static const uint8_t payload[] = {0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x02, 0x00, 0x00, 0x03, 0xff, 0x00, 0x00, 0x04, 0x80};
        bw w;
        memset(&w, 0, sizeof w);
        for (size_t i = 0; i < sizeof payload; i++) bw_u(&w, 8, payload[i]);
        uint8_t nal[64], back[64];
        const int n = nal_wrap(nal, sizeof nal, 0x06, &w);
        T_CHECK(n > 0, "nal_wrap falhou");
        for (int i = 4; i + 2 < n; i++) T_CHECK(!(nal[i] == 0 && nal[i + 1] == 0 && nal[i + 2] <= 2), "sequência proibida 00 00 0%d no NAL", nal[i + 2]);
        const int m = first_nal_rbsp(nal, n, back);
        T_CHECK(m == (int)sizeof payload + 1 && !memcmp(back + 1, payload, sizeof payload), "prevenção de emulação não voltou igual");
    }
    // SPS malicioso: corte enorme (perto de 2^32) virava negativo no int e
    // passava na conta do tamanho; tem que ser recusado (e o normal, aceito)
    for (int evil = 0; evil < 2; evil++) {
        bw w;
        memset(&w, 0, sizeof w);
        bw_u(&w, 8, 66);   // profile_idc (baseline)
        bw_u(&w, 8, 0xC0); // constraint
        bw_u(&w, 8, 31);   // level_idc
        bw_ue(&w, 0);      // seq_parameter_set_id
        bw_ue(&w, 0);      // log2_max_frame_num_minus4
        bw_ue(&w, 2);      // pic_order_cnt_type
        bw_ue(&w, 1);      // max_num_ref_frames
        bw_u(&w, 1, 0);    // gaps
        bw_ue(&w, 9);      // 160 px
        bw_ue(&w, 8);      // 144 px
        bw_u(&w, 1, 1);    // frame_mbs_only
        bw_u(&w, 1, 1);    // direct_8x8
        bw_u(&w, 1, 1);    // frame_cropping_flag
        bw_ue(&w, evil ? 0xFFFFFFFEu : 0); // esquerda
        bw_ue(&w, evil ? 0x80000001u : 8); // direita
        bw_ue(&w, 0);
        bw_ue(&w, 0);
        bw_u(&w, 1, 0); // sem VUI
        bw_u(&w, 1, 1); // bit de parada
        br b = {w.buf, (w.bits + 7) / 8, 0, 0};
        h264_sps s;
        const int r = parse_sps(&b, &s);
        if (evil) T_CHECK(r != 0, "SPS com corte enorme passou (esquerda %d, direita %d)", s.crop_l, s.crop_r);
        else T_CHECK(r == 0 && s.crop_r == 16 && s.mb_w * 16 - s.crop_l - s.crop_r == 144, "SPS com corte normal não passou");
    }
    // SPS/PPS do encoder lidos pelo parser do decoder, conferidos com os parâmetros do driver
    static const struct {
        int w, h, fps, bitrate, main;
    } cfgs[] = {{1920, 1080, 30, 4000000, 1}, {1366, 768, 60, 2500000, 0}, {64, 48, 5, 100000, 1}, {3840, 2160, 60, 20000000, 1},
                {1280, 720, 30, 2000000, 0}, {2560, 1440, 144, 30000000, 1}, {1024, 768, 30, 1500000, 1}};
    for (size_t i = 0; i < sizeof cfgs / sizeof cfgs[0]; i++) {
        enc_hdr c;
        enc_hdr_init(&c, cfgs[i].w, cfgs[i].h, cfgs[i].fps, cfgs[i].bitrate, cfgs[i].main);
        uint8_t nal[512], rbsp[512];
        bw w;
        write_sps(&w, &c);
        int n = nal_wrap(nal, sizeof nal, 0x67, &w);
        T_CHECK(n > 0, "SPS não coube");
        int m = first_nal_rbsp(nal, n, rbsp);
        T_CHECK(m > 1 && rbsp[0] == 0x67, "SPS: cabeçalho do NAL");
        br b = {rbsp, m, 8, 0};
        h264_sps s;
        T_CHECK(parse_sps(&b, &s) == 0, "SPS %dx%d não passou no parser", c.w, c.h);
        T_CHECK(s.profile_idc == (cfgs[i].main ? 77 : 66) && s.constraint == (cfgs[i].main ? 0 : 0xC0), "SPS: perfil %d/%x", s.profile_idc, s.constraint);
        T_CHECK(s.level_idc == c.level_idc && s.level_idc >= 30, "SPS: nível %d", s.level_idc);
        T_CHECK(s.mb_w * 16 - s.crop_l - s.crop_r == c.w && s.map_h * 16 - s.crop_t - s.crop_b == c.h && s.crop_l == 0 && s.crop_t == 0,
                "SPS: tamanho %dx%d virou %dx%d", c.w, c.h, s.mb_w * 16 - s.crop_r, s.map_h * 16 - s.crop_b);
        T_CHECK(s.frame_mbs_only && s.chroma_format_idc == 1 && s.max_num_ref_frames == 1 && !s.gaps_allowed && s.direct_8x8, "SPS: estrutura");
        T_CHECK(s.poc_type == 0 && s.log2_max_poc_lsb == LOG2_MAX_POC_LSB && s.log2_max_frame_num == LOG2_MAX_FRAME_NUM, "SPS: POC/frame_num");
        T_CHECK(s.vui && s.vui_matrix == 6 && s.vui_full_range == 0 && s.vui_reorder == 0 && s.vui_max_dec == 1 && s.vui_mv_over_bounds == 1,
                "SPS: VUI (matriz %d, faixa %d, reordenação %d, dpb %d)", s.vui_matrix, s.vui_full_range, s.vui_reorder, s.vui_max_dec);
        T_CHECK(s.vui_num_units == 1 && s.vui_time_scale == (uint32_t)c.fps * 2, "SPS: timing %u/%u", s.vui_num_units, s.vui_time_scale);
        // os mesmos valores nos parâmetros de sequência do VA-API (o driver escreve as fatias com eles)
        VAEncSequenceParameterBufferH264 sq;
        fill_seq(&sq, &c, cfgs[i].bitrate);
        T_CHECK(sq.picture_width_in_mbs == s.mb_w && sq.picture_height_in_mbs == s.map_h && sq.level_idc == s.level_idc, "seq: tamanho/nível");
        T_CHECK(sq.seq_fields.bits.log2_max_frame_num_minus4 + 4 == (uint32_t)s.log2_max_frame_num &&
                    sq.seq_fields.bits.log2_max_pic_order_cnt_lsb_minus4 + 4 == (uint32_t)s.log2_max_poc_lsb &&
                    sq.seq_fields.bits.pic_order_cnt_type == (uint32_t)s.poc_type && sq.max_num_ref_frames == (uint32_t)s.max_num_ref_frames &&
                    sq.seq_fields.bits.frame_mbs_only_flag == (uint32_t)s.frame_mbs_only &&
                    sq.seq_fields.bits.direct_8x8_inference_flag == (uint32_t)s.direct_8x8 && sq.seq_fields.bits.chroma_format_idc == 1,
                "seq: campos diferentes do SPS");
        T_CHECK(sq.frame_cropping_flag == (s.crop_r || s.crop_b) && sq.frame_crop_right_offset * 2 == (uint32_t)s.crop_r &&
                    sq.frame_crop_bottom_offset * 2 == (uint32_t)s.crop_b && sq.frame_crop_left_offset == 0 && sq.frame_crop_top_offset == 0,
                "seq: corte diferente do SPS");
        T_CHECK(sq.num_units_in_tick == s.vui_num_units && sq.time_scale == s.vui_time_scale && sq.vui_parameters_present_flag, "seq: timing");

        write_pps(&w, &c);
        n = nal_wrap(nal, sizeof nal, 0x68, &w);
        m = first_nal_rbsp(nal, n, rbsp);
        T_CHECK(m > 1 && rbsp[0] == 0x68, "PPS: cabeçalho do NAL");
        h264_sps *tab[32] = {0};
        tab[0] = &s;
        b = (br){rbsp, m, 8, 0};
        h264_pps p;
        T_CHECK(parse_pps(&b, &p, tab) == 0, "PPS não passou no parser");
        VAEncPictureParameterBufferH264 pp;
        memset(&pp, 0, sizeof pp);
        fill_pic_fields(&pp, &c);
        T_CHECK(p.id == pp.pic_parameter_set_id && p.sps_id == pp.seq_parameter_set_id && p.cabac == (int)pp.pic_fields.bits.entropy_coding_mode_flag &&
                    p.cabac == cfgs[i].main,
                "PPS: ids/entropia");
        T_CHECK(p.pic_init_qp == pp.pic_init_qp && p.num_ref_idx_default[0] == pp.num_ref_idx_l0_active_minus1 + 1 &&
                    p.deblocking_filter_control_present == (int)pp.pic_fields.bits.deblocking_filter_control_present_flag &&
                    p.chroma_qp_index_offset == pp.chroma_qp_index_offset && !p.weighted_pred && !p.transform_8x8 && !p.bottom_field_pic_order &&
                    !p.redundant_pic_cnt_present && !p.constrained_intra_pred,
                "PPS: campos diferentes dos parâmetros do quadro");
        // fatias com bits aleatórios: nada fora da faixa passa pro driver
        h264_pps *ptab[256] = {0};
        ptab[p.id] = &p;
        uint32_t x = 0x9e3779b9u ^ (uint32_t)i;
        int ok = 0;
        for (int k = 0; k < 10000; k++) {
            uint8_t junk[48];
            for (size_t j = 0; j < sizeof junk; j++) {
                x ^= x << 13, x ^= x >> 17, x ^= x << 5;
                junk[j] = (uint8_t)x;
            }
            junk[0] = (k & 1) ? 0x65 : 0x41; // IDR / P com referência
            junk[1] |= 0x80;                  // first_mb = 0 de vez em quando (ue "1")
            if (k & 2) junk[1] = 0xB8;        // first_mb 0, slice_type 0 ou 2..., pps 0
            br fb = {junk, (int)sizeof junk, 0, 0};
            h264_slice sh;
            if (parse_slice(&fb, &sh, (h264_pps *const *)ptab, (h264_sps *const *)tab) != 0) continue;
            ok++;
            const int qp = p.pic_init_qp + sh.slice_qp_delta;
            T_CHECK(sh.first_mb >= 0 && sh.first_mb < s.mb_w * s.map_h && sh.cabac_init_idc >= 0 && sh.cabac_init_idc <= 2 && qp >= 0 &&
                        qp <= 51 && sh.disable_deblocking >= 0 && sh.disable_deblocking <= 2 && sh.alpha >= -6 && sh.alpha <= 6 &&
                        sh.beta >= -6 && sh.beta <= 6 && sh.num_ref_idx[0] >= 1 && sh.num_ref_idx[0] <= 32 && sh.nmod <= 40 && sh.nmmco <= 72,
                    "fatia aleatória passou com campo fora da faixa (first_mb %d, qp %d)", sh.first_mb, qp);
        }
        T_CHECK(ok > 0, "nenhuma fatia aleatória passou (o teste não testou nada)");
    }
    // nível: 1080p30 -> 4.0, 1080p60 -> 4.2, 4K60 -> 5.2, 720p30 -> 3.1
    T_CHECK(pick_level(120, 68, 30, 4000000) == 40 && pick_level(120, 68, 60, 8000000) == 42 && pick_level(240, 135, 60, 20000000) == 52 &&
                pick_level(80, 45, 30, 2000000) == 31,
            "nível escolhido errado");
    // matrizes padrão em ordem raster
    {
        uint8_t l4[16], l8[64];
        default4(l4, 1);
        default8(l8, 0);
        T_CHECK(l4[0] == 6 && l4[1] == 13 && l4[4] == 13 && l4[15] == 42 && l8[0] == 9 && l8[63] == 35 && l8[8] == 13, "matriz padrão");
    }
    return 0;
}

// ================================================================ conversor (VPP)
// Captura → encoder sem passar pela CPU em Intel/AMD: o DMA-BUF que o
// compositor entrega (RGB) é importado como superfície, e o processador de
// vídeo da placa (VPP) recorta, escala e converte pra NV12 numa superfície
// que o encoder lê direto (mesmo dispositivo, ver shared_*). Ao abrir, um
// autoteste converte uma imagem conhecida e compara com a conversão da CPU
// (hwenc_to_nv12): cor errada (outra matriz, outra faixa) = não liga.

#define VAPP_SLOTS 5
#define VAPP_IMPORTS 16

struct vapp {
    VADisplay dpy;
    VAConfigID cfg;
    VAContextID ctx;
    struct {
        const void *key;
        VASurfaceID s;
    } imports[VAPP_IMPORTS];
    VASurfaceID slot[VAPP_SLOTS];
    int slot_w[VAPP_SLOTS], slot_h[VAPP_SLOTS];
    VASurfaceID prev;
    int prev_w, prev_h;
};

static int vapp_blit(vapp *p, VASurfaceID in, int x, int y, int w, int h, VASurfaceID out, int ow, int oh) {
    VAProcPipelineParameterBuffer pp;
    memset(&pp, 0, sizeof pp);
    VARectangle src = {(int16_t)x, (int16_t)y, (uint16_t)w, (uint16_t)h};
    VARectangle dst = {0, 0, (uint16_t)ow, (uint16_t)oh};
    pp.surface = in;
    pp.surface_region = &src;
    pp.output_region = &dst;
    pp.output_background_color = 0xff000000; // preto onde sobra (alinhamento de 16)
    pp.surface_color_standard = VAProcColorStandardSRGB;
    pp.output_color_standard = VAProcColorStandardBT601; // como a conversão da CPU
    pp.input_color_properties.color_range = VA_SOURCE_RANGE_FULL;
    pp.output_color_properties.color_range = VA_SOURCE_RANGE_REDUCED;
    pp.filter_flags = VA_FILTER_SCALING_HQ;
    VABufferID buf = VA_INVALID_ID;
    if (va.CreateBuffer(p->dpy, p->ctx, VAProcPipelineParameterBufferType, sizeof pp, 1, &pp, &buf) != VA_STATUS_SUCCESS) return -1;
    int rc = -1;
    if (va.BeginPicture(p->dpy, p->ctx, out) == VA_STATUS_SUCCESS) {
        int ok = va.RenderPicture(p->dpy, p->ctx, &buf, 1) == VA_STATUS_SUCCESS;
        ok = va.EndPicture(p->dpy, p->ctx) == VA_STATUS_SUCCESS && ok;
        if (ok && va.SyncSurface(p->dpy, out) == VA_STATUS_SUCCESS) rc = 0;
    }
    va.DestroyBuffer(p->dpy, buf);
    return rc;
}

// Superfície NV12 (lida/escrita pela CPU só no autoteste e na prévia).
static int vapp_nv12_surface(vapp *p, int w, int h, VASurfaceID *s) {
    return va.CreateSurfaces(p->dpy, VA_RT_FORMAT_YUV420, (unsigned)w, (unsigned)h, s, 1, NULL, 0) == VA_STATUS_SUCCESS ? 0 : -1;
}

// Lê uma superfície NV12 pra memória (y w x h, uv w x h/2). 0 = ok.
static int vapp_read_nv12(vapp *p, VASurfaceID s, int w, int h, uint8_t *y, uint8_t *uv) {
    VAImage img;
    VAImageFormat f;
    memset(&f, 0, sizeof f);
    f.fourcc = VA_FOURCC_NV12;
    f.byte_order = VA_LSB_FIRST;
    f.bits_per_pixel = 12;
    if (va.CreateImage(p->dpy, &f, w, h, &img) != VA_STATUS_SUCCESS) return -1;
    int rc = -1;
    if (va.GetImage(p->dpy, s, 0, 0, (unsigned)w, (unsigned)h, img.image_id) == VA_STATUS_SUCCESS) {
        void *ptr = NULL;
        if (va.MapBuffer(p->dpy, img.buf, &ptr) == VA_STATUS_SUCCESS) {
            const uint8_t *b = ptr;
            for (int r = 0; r < h; r++) memcpy(y + (size_t)r * w, b + img.offsets[0] + (size_t)r * img.pitches[0], (size_t)w);
            for (int r = 0; r < h / 2; r++) memcpy(uv + (size_t)r * w, b + img.offsets[1] + (size_t)r * img.pitches[1], (size_t)w);
            va.UnmapBuffer(p->dpy, img.buf);
            rc = 0;
        }
    }
    va.DestroyImage(p->dpy, img.image_id);
    return rc;
}

// Autoteste: um degradê BGRX conhecido pelo VPP e pela CPU; tem que bater.
static int vapp_selftest(vapp *p, char *why, int whylen) {
    enum { W = 64, H = 64 };
    static uint8_t px[W * H * 4];
    synth_frame(px, W, H, 0);
    VASurfaceAttrib at;
    memset(&at, 0, sizeof at);
    at.type = VASurfaceAttribPixelFormat;
    at.flags = VA_SURFACE_ATTRIB_SETTABLE;
    at.value.type = VAGenericValueTypeInteger;
    at.value.value.i = (int)VA_FOURCC_BGRX;
    VASurfaceID in = VA_INVALID_ID, out = VA_INVALID_ID;
    if (va.CreateSurfaces(p->dpy, VA_RT_FORMAT_RGB32, W, H, &in, 1, &at, 1) != VA_STATUS_SUCCESS) {
        snprintf(why, whylen, "autoteste do VPP: sem superfície RGB");
        return -1;
    }
    int rc = -1;
    VAImageFormat f;
    memset(&f, 0, sizeof f);
    f.fourcc = VA_FOURCC_BGRX;
    f.byte_order = VA_LSB_FIRST;
    f.bits_per_pixel = 32;
    f.depth = 24;
    f.red_mask = 0x00ff0000;
    f.green_mask = 0x0000ff00;
    f.blue_mask = 0x000000ff;
    VAImage img;
    img.image_id = VA_INVALID_ID;
    static uint8_t gy[W * H], guv[W * H / 2], cy[W * H], cuv[W * H / 2];
    if (va.CreateImage(p->dpy, &f, W, H, &img) == VA_STATUS_SUCCESS) {
        void *ptr = NULL;
        if (va.MapBuffer(p->dpy, img.buf, &ptr) == VA_STATUS_SUCCESS) {
            for (int r = 0; r < H; r++) memcpy((uint8_t *)ptr + img.offsets[0] + (size_t)r * img.pitches[0], px + (size_t)r * W * 4, W * 4);
            va.UnmapBuffer(p->dpy, img.buf);
            if (va.PutImage(p->dpy, in, img.image_id, 0, 0, W, H, 0, 0, W, H) == VA_STATUS_SUCCESS && vapp_nv12_surface(p, W, H, &out) == 0 &&
                vapp_blit(p, in, 0, 0, W, H, out, W, H) == 0 && vapp_read_nv12(p, out, W, H, gy, guv) == 0) {
                hwenc_to_nv12(px, W * 4, W, H, HWENC_BGRX, cy, W, cuv, W);
                double dy = 0, duv = 0;
                int worst = 0;
                for (int i = 0; i < W * H; i++) {
                    const int d = abs((int)gy[i] - (int)cy[i]);
                    dy += d;
                    if (d > worst) worst = d;
                }
                for (int i = 0; i < W * H / 2; i++) duv += abs((int)guv[i] - (int)cuv[i]);
                dy /= W * H;
                duv /= W * H / 2;
                hwenc_logf("VPP autoteste: diferença média Y %.2f, UV %.2f, pior Y %d", dy, duv, worst);
                if (dy <= 2.5 && duv <= 3.5 && worst <= 16) rc = 0;
                else snprintf(why, whylen, "autoteste do VPP: cor diferente da CPU (Y %.1f, UV %.1f)", dy, duv);
            } else
                snprintf(why, whylen, "autoteste do VPP: a conversão falhou");
        }
        va.DestroyImage(p->dpy, img.image_id);
    } else
        snprintf(why, whylen, "autoteste do VPP: sem imagem BGRX");
    if (out != VA_INVALID_ID) va.DestroySurfaces(p->dpy, &out, 1);
    va.DestroySurfaces(p->dpy, &in, 1);
    return rc;
}

void vapp_close(vapp *p) {
    if (!p) return;
    vapp_forget(p, NULL);
    for (int i = 0; i < VAPP_SLOTS; i++)
        if (p->slot[i] != VA_INVALID_ID) va.DestroySurfaces(p->dpy, &p->slot[i], 1);
    if (p->prev != VA_INVALID_ID) va.DestroySurfaces(p->dpy, &p->prev, 1);
    if (p->ctx != VA_INVALID_ID) va.DestroyContext(p->dpy, p->ctx);
    if (p->cfg != VA_INVALID_ID) va.DestroyConfig(p->dpy, p->cfg);
    free(p);
    shared_release();
}

vapp *vapp_open(char *err, int errlen) {
    if (getenv("LARPER_SEM_VAAPI")) {
        set_err(err, errlen, "desligado%s", "");
        return NULL;
    }
    char why[200] = "";
    if (shared_acquire(why, sizeof why) < 0) {
        set_err(err, errlen, "VA-API: %s", why);
        return NULL;
    }
    vapp *p = calloc(1, sizeof *p);
    if (!p) {
        shared_release();
        return NULL;
    }
    p->dpy = g_shared.dpy;
    p->cfg = VA_INVALID_ID;
    p->ctx = VA_INVALID_ID;
    p->prev = VA_INVALID_ID;
    for (int i = 0; i < VAPP_SLOTS; i++) p->slot[i] = VA_INVALID_ID;
    if (va.CreateConfig(p->dpy, VAProfileNone, VAEntrypointVideoProc, NULL, 0, &p->cfg) != VA_STATUS_SUCCESS ||
        va.CreateContext(p->dpy, p->cfg, 0, 0, 0, NULL, 0, &p->ctx) != VA_STATUS_SUCCESS) {
        set_err(err, errlen, "VA-API: o VPP não abriu%s", "");
        vapp_close(p);
        return NULL;
    }
    if (vapp_selftest(p, why, sizeof why) < 0) {
        set_err(err, errlen, "VA-API: %s", why);
        vapp_close(p);
        return NULL;
    }
    return p;
}

void vapp_forget(vapp *p, const void *key) {
    for (int i = 0; i < VAPP_IMPORTS; i++) {
        if (!p->imports[i].key || (key && p->imports[i].key != key)) continue;
        va.DestroySurfaces(p->dpy, &p->imports[i].s, 1);
        p->imports[i].key = NULL;
    }
}

// Importa (uma vez por buffer `key`) o DMA-BUF RGB do compositor.
static VASurfaceID vapp_import(vapp *p, const void *key, const vapp_src *src) {
    int free_i = -1;
    for (int i = 0; i < VAPP_IMPORTS; i++) {
        if (p->imports[i].key == key) return p->imports[i].s;
        if (!p->imports[i].key && free_i < 0) free_i = i;
    }
    if (free_i < 0) {
        vapp_forget(p, NULL);
        free_i = 0;
    }
    // DRM → VA (mesma ordem de bytes: XR24 = BGRX na memória)
    uint32_t vf = 0;
    switch (src->drm_fourcc) {
    case 0x34325258: vf = VA_FOURCC_BGRX; break; // XR24
    case 0x34325241: vf = VA_FOURCC_BGRA; break; // AR24
    case 0x34324258: vf = VA_FOURCC_RGBX; break; // XB24
    case 0x34324241: vf = VA_FOURCC_RGBA; break; // AB24
    default: return VA_INVALID_ID;
    }
    VADRMPRIMESurfaceDescriptor d;
    memset(&d, 0, sizeof d);
    d.fourcc = vf;
    d.width = (uint32_t)src->width;
    d.height = (uint32_t)src->height;
    d.num_objects = (uint32_t)src->planes;
    d.num_layers = 1;
    d.layers[0].drm_format = src->drm_fourcc;
    d.layers[0].num_planes = (uint32_t)src->planes;
    for (int i = 0; i < src->planes && i < 4; i++) {
        d.objects[i].fd = src->fd[i];
        const off_t end = lseek(src->fd[i], 0, SEEK_END);
        d.objects[i].size = end > 0 ? (uint32_t)end : 0;
        d.objects[i].drm_format_modifier = src->modifier;
        d.layers[0].object_index[i] = (uint32_t)i;
        d.layers[0].offset[i] = (uint32_t)src->offset[i];
        d.layers[0].pitch[i] = (uint32_t)src->pitch[i];
    }
    VASurfaceAttrib at[2];
    memset(at, 0, sizeof at);
    at[0].type = VASurfaceAttribMemoryType;
    at[0].flags = VA_SURFACE_ATTRIB_SETTABLE;
    at[0].value.type = VAGenericValueTypeInteger;
    at[0].value.value.i = VA_SURFACE_ATTRIB_MEM_TYPE_DRM_PRIME_2;
    at[1].type = VASurfaceAttribExternalBufferDescriptor;
    at[1].flags = VA_SURFACE_ATTRIB_SETTABLE;
    at[1].value.type = VAGenericValueTypePointer;
    at[1].value.value.p = &d;
    VASurfaceID s = VA_INVALID_ID;
    if (va.CreateSurfaces(p->dpy, VA_RT_FORMAT_RGB32, (unsigned)src->width, (unsigned)src->height, &s, 1, at, 2) != VA_STATUS_SUCCESS) return VA_INVALID_ID;
    p->imports[free_i].key = key;
    p->imports[free_i].s = s;
    return s;
}

int vapp_convert(vapp *p, const void *key, const vapp_src *src, int x, int y, int w, int h, int ow, int oh, int slot) {
    if (slot < 0 || slot >= VAPP_SLOTS) return -1;
    const VASurfaceID in = vapp_import(p, key, src);
    if (in == VA_INVALID_ID) return -1;
    // a superfície do slot no tamanho que o encoder usa (alinhado em 16)
    const int aw = (ow + 15) & ~15, ah = (oh + 15) & ~15;
    if (p->slot[slot] == VA_INVALID_ID || p->slot_w[slot] != aw || p->slot_h[slot] != ah) {
        if (p->slot[slot] != VA_INVALID_ID) va.DestroySurfaces(p->dpy, &p->slot[slot], 1);
        p->slot[slot] = VA_INVALID_ID;
        if (vapp_nv12_surface(p, aw, ah, &p->slot[slot]) < 0) return -1;
        p->slot_w[slot] = aw;
        p->slot_h[slot] = ah;
    }
    return vapp_blit(p, in, x, y, w, h, p->slot[slot], ow, oh);
}

uint32_t vapp_slot_surface(vapp *p, int slot) {
    return slot >= 0 && slot < VAPP_SLOTS ? p->slot[slot] : VA_INVALID_ID;
}

int vapp_preview(vapp *p, const void *key, const vapp_src *src, int x, int y, int w, int h, int pw, int ph, uint8_t *rgba) {
    const VASurfaceID in = vapp_import(p, key, src);
    if (in == VA_INVALID_ID || pw < 2 || ph < 2) return -1;
    pw &= ~1;
    ph &= ~1;
    if (p->prev == VA_INVALID_ID || p->prev_w != pw || p->prev_h != ph) {
        if (p->prev != VA_INVALID_ID) va.DestroySurfaces(p->dpy, &p->prev, 1);
        p->prev = VA_INVALID_ID;
        if (vapp_nv12_surface(p, pw, ph, &p->prev) < 0) return -1;
        p->prev_w = pw;
        p->prev_h = ph;
    }
    if (vapp_blit(p, in, x, y, w, h, p->prev, pw, ph) < 0) return -1;
    uint8_t *yv = malloc((size_t)pw * ph * 3 / 2);
    if (!yv) return -1;
    int rc = vapp_read_nv12(p, p->prev, pw, ph, yv, yv + (size_t)pw * ph);
    if (rc == 0) {
        // NV12 (BT.601, faixa reduzida) → RGBA, só pra prévia
        const uint8_t *uv = yv + (size_t)pw * ph;
        for (int r = 0; r < ph; r++) {
            for (int c = 0; c < pw; c++) {
                const int Y = yv[(size_t)r * pw + c] - 16;
                const int U = uv[(size_t)(r / 2) * pw + (c & ~1)] - 128;
                const int V = uv[(size_t)(r / 2) * pw + (c & ~1) + 1] - 128;
                int R = (298 * Y + 409 * V + 128) >> 8;
                int G = (298 * Y - 100 * U - 208 * V + 128) >> 8;
                int B = (298 * Y + 516 * U + 128) >> 8;
                uint8_t *o = rgba + ((size_t)r * pw + c) * 4;
                o[0] = (uint8_t)(R < 0 ? 0 : R > 255 ? 255 : R);
                o[1] = (uint8_t)(G < 0 ? 0 : G > 255 ? 255 : G);
                o[2] = (uint8_t)(B < 0 ? 0 : B > 255 ? 255 : B);
                o[3] = 255;
            }
        }
    }
    free(yv);
    return rc;
}

int vaenc_is_shared(vaenc *e) {
    return e && e->shared;
}

int vaenc_encode_surface(vaenc *e, uint32_t surface, int force_idr, const uint8_t **out, int *out_len, int *is_idr) {
    if (!e->shared || surface == VA_INVALID_ID) return -1;
    return encode_from(e, (VASurfaceID)surface, force_idr, out, out_len, is_idr);
}
