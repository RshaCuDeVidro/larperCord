// H.264 pela placa de vídeo: NVENC (NVIDIA, Linux e Windows); no Windows, o
// Media Foundation (Intel, AMD, qualquer placa); no Linux, o VA-API (Intel,
// AMD). As bibliotecas do driver são carregadas na hora (dlopen /
// LoadLibrary): sem nenhuma, hwenc_open falha e quem chama codifica no
// processador (o FFmpeg). Usado por src/platform/hwenc.zig.
//
// O que sai é o que a chamada do Discord pede: Annex B, perfil Baseline
// (Constrained Baseline no VA-API; Main só onde o Baseline não abre), sem
// quadros B, um quadro sai para cada um que entra, SPS e PPS antes de todo
// IDR, e a taxa com teto em meio segundo de buffer. O IDR periódico (a cada
// 3 s na tela) quem pede é o Zig.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct hwenc hwenc;

// Formatos da imagem que entra: 4 bytes por pixel (BGRX/RGBX), ou I420
// contínuo (Y w*h, U e V (w/2)*(h/2)) com stride = w.
enum { HWENC_BGRX = 0, HWENC_RGBX = 1, HWENC_I420 = 2 };

// Quais encoders tentar (bits), na ordem NVENC, Media Foundation, VA-API.
enum { HWENC_NVENC = 1, HWENC_MF = 2, HWENC_VAAPI = 4 };

// Abre o primeiro de `which` que abrir. screen_mode = 1 pra tela (texto),
// 0 pra câmera. NULL + o motivo de cada um em err.
hwenc *hwenc_open(int which, int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);

// Peso do encoder da placa (vale no próximo hwenc_open): 0 = leve, 1 =
// equilibrado (o padrão), 2 = qualidade.
void hwenc_set_effort(int effort);

// Codifica um quadro. *out aponta pra um buffer interno válido até a próxima
// chamada (pode ter 0 bytes: o Media Foundation às vezes entrega no próximo).
// 0 = ok.
int hwenc_encode(hwenc *e, const uint8_t *pixels, int stride, int format, int force_idr,
                 const uint8_t **out, int *out_len, int *is_idr);

// Qual abriu (HWENC_NVENC, HWENC_MF ou HWENC_VAAPI).
int hwenc_kind(hwenc *e);

// O quadro já está na memória da placa (ponteiro CUDA, só o NVENC; ver
// cudagl.c)?
int hwenc_accepts_cuda(hwenc *e);
// É o VA-API? Aí o "ponteiro" do hwenc_encode_dev é uma superfície NV12 do
// conversor (vapp, hwva.h).
int hwenc_is_va(hwenc *e);
// Windows: o encoder (Media Foundation) recebe a textura NV12 da captura.
int hwenc_accepts_d3d(hwenc *e);
// Windows: como hwenc_open, mas o Media Foundation recebe as texturas NV12
// do dispositivo D3D11 da captura (d3dvp_win.c).
hwenc *hwenc_open_d3d(void *d3d_dev, int which, int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);
int hwenc_is_mf(hwenc *e);

// Codifica um quadro que já está na placa: ponteiro CUDA (BGRX/RGBX, pitch),
// superfície VA ou textura D3D11. 0 = ok.
int hwenc_encode_dev(hwenc *e, uint64_t dev, int pitch, int format, int force_idr,
                     const uint8_t **out, int *out_len, int *is_idr);

void hwenc_set_bitrate(hwenc *e, int bitrate);
// O ritmo de verdade dos quadros (o controle de taxa divide a taxa por ele).
void hwenc_set_fps(hwenc *e, int fps);
const char *hwenc_name(hwenc *e);
void hwenc_close(hwenc *e);

// O registro (quem chama liga): uma linha por mensagem, sem o \n.
extern void (*hwenc_log_fn)(const char *line);
void hwenc_logf(const char *fmt, ...);

// BGRX/RGBX/I420 → NV12 com o pitch de cada plano (Media Foundation e VA-API).
void hwenc_to_nv12(const uint8_t *src, int stride, int w, int h, int format, uint8_t *y, int ys, uint8_t *uv, int uvs);

#ifdef __cplusplus
}
#endif
