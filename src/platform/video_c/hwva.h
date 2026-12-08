// VA-API (Linux: Intel/AMD): o encoder H.264 (pelo despachante hwenc.c) e o
// conversor da captura (VPP). Declarado aqui para o Zig e para os testes.
#pragma once
#include <stdint.h>

#include "capture.h"
#include "hwenc.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct vaenc vaenc;

vaenc *vaenc_open(int width, int height, int fps, int bitrate, int screen_mode, char *err, int errlen);
int vaenc_encode(vaenc *e, const uint8_t *pixels, int stride, int format, int force_idr, const uint8_t **out, int *out_len, int *is_idr);
void vaenc_set_bitrate(vaenc *e, int bitrate);
const char *vaenc_name(vaenc *e);
void vaenc_close(vaenc *e);

// Encoder no dispositivo compartilhado com o conversor (aceita as superfícies dele)?
int vaenc_is_shared(vaenc *e);
// Codifica uma superfície NV12 do conversor (vapp_slot_surface). 0 = ok.
int vaenc_encode_surface(vaenc *e, uint32_t surface, int force_idr, const uint8_t **out, int *out_len, int *is_idr);

// O decodificador do autoteste do encoder (o app liga o do FFmpeg). Sem ele,
// o autoteste confere só os NALs de cada quadro.
typedef struct hwva_dec_ops {
    void *(*open)(void);
    // Um quadro em Annex B. 0 = saiu a imagem, em I420 (planos válidos até a
    // próxima chamada).
    int (*decode)(void *d, const uint8_t *data, int len, const uint8_t **y, const uint8_t **u, const uint8_t **v, int *ys, int *uvs, int *w, int *h);
    void (*close)(void *d);
} hwva_dec_ops;
void hwva_set_dec_ops(const hwva_dec_ops *ops);

// ---- Conversor da captura (Intel/AMD, VPP): DMA-BUF RGB do compositor →
// NV12 na placa, recortado e escalado, numa superfície que o encoder lê direto.
typedef struct vapp vapp;
typedef cap_dmabuf vapp_src;
// Abre (VPP + encoder H.264 no mesmo driver) e faz o autoteste de cor.
vapp *vapp_open(char *err, int errlen);
void vapp_close(vapp *p);
// Recorta (x, y, w, h), escala pra ow x oh e converte pra NV12 no slot.
// `key` identifica o buffer (a importação fica guardada). 0 = ok.
int vapp_convert(vapp *p, const void *key, const vapp_src *src, int x, int y, int w, int h, int ow, int oh, int slot);
uint32_t vapp_slot_surface(vapp *p, int slot);
// Prévia pequena em RGBA (pw x ph). 0 = ok.
int vapp_preview(vapp *p, const void *key, const vapp_src *src, int x, int y, int w, int h, int pw, int ph, uint8_t *rgba);
// Esquece a importação do buffer `key` (NULL = todas).
void vapp_forget(vapp *p, const void *key);

// Teste sem placa: gera SPS/PPS do encoder (vários tamanhos/perfis), lê de
// volta com o leitor de cabeçalhos e confere com os parâmetros que iriam pro
// driver. 0 = ok; senão o motivo em err.
int hwva_test_headers(char *err, int errlen);

#ifdef __cplusplus
}
#endif
