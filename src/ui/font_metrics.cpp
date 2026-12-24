// As bindings em C do ImGui deixam ImFontBaked opaco (tem campos de bits), e a
// linha de base dos runs do `label` precisa do Ascent de cada fonte e tamanho.
#include "imgui.h"
#include "imgui_internal.h"
#include "misc/freetype/imgui_freetype.h"

extern "C" float larper_font_ascent(ImFont* font, float size) {
    return font->GetFontBaked(size)->Ascent;
}

// Onde o ImGui quebra uma linha da caixa de texto com WordWrap (InputTextLineIndexBuild).
extern "C" const char* larper_input_wrap(ImFont* font, float size, const char* s, const char* end, float wrap) {
    return ImFontCalcWordWrapPositionEx(font, size, s, end, wrap, ImDrawTextFlags_WrapKeepBlanks);
}

// Põe uma fonte já mesclada na posição `pos` de `font`: para um mesmo caractere, vence a
// que vem primeiro. A ordem que vale é a da lista do atlas (ImFontAtlasBuildUpdatePointers).
extern "C" void larper_font_source_to(ImFont* font, const void* data, int font_no, int pos) {
    ImFontAtlas* atlas = font->OwnerAtlas;
    // Os dados de cada tamanho seguem a ordem das fontes: esses saem antes de mudar.
    ImFontAtlasFontDiscardBakes(atlas, font, 0);
    int to = -1, from = -1, seen = 0;
    for (int i = 0; i < atlas->Sources.Size; i++) {
        const ImFontConfig& src = atlas->Sources[i];
        if (src.DstFont != font) continue;
        if (seen == pos) to = i;
        if (src.FontData == data && (int)src.FontNo == font_no) from = i;
        seen++;
    }
    if (to < 0 || from <= to) return;
    ImFontConfig moved = atlas->Sources[from];
    memmove(&atlas->Sources[to + 1], &atlas->Sources[to], (size_t)(from - to) * sizeof(ImFontConfig));
    atlas->Sources[to] = moved;
    ImFontAtlasBuildUpdatePointers(atlas);
}

// Quantas entradas a tabela de caracteres dessa fonte+tamanho tem (o QA confere
// que um emoji não reserva a tabela até U+1F600).
extern "C" int larper_font_index_size(ImFont* font, float size) {
    return font->GetFontBaked(size)->IndexLookup.Size;
}

// O sublinhado do texto em conversão do IME (ui/ime.zig), nas posições que o
// ImGui acabou de calcular para o InputText ativo.
extern "C" void larper_input_underline(int start, int len, unsigned int col, float thickness) {
    ImGui::InputTextDrawUnderline(start, len, (ImU32)col, thickness);
}

// Põe a janela atual (entre Begin e End) na frente das outras sem pegar o foco do
// teclado: quem está digitando em outra janela continua digitando. As bindings em C
// não expõem a função interna.
extern "C" void larper_window_to_front(void) {
    ImGui::BringWindowToDisplayFront(ImGui::GetCurrentWindow());
}

// Uma fonte reserva de outra escrita (fonts.zig, marcada com `tag` no nome) ganhou mais um
// bloco do Unicode: passa a valer fora destas faixas. A mesma fonte no atlas, sem abrir outra
// face do FreeType. As letras já carregadas saem, como numa fonte nova mesclada (AddFont).
extern "C" void larper_font_source_exclude(ImFont* font, const void* data, int font_no, const char* tag, const ImWchar* ranges) {
    int size = 0;
    while (ranges[size] != 0) size++;
    IM_ASSERT((size & 1) == 0 && size <= 64);
    for (ImFontConfig* src : font->Sources) {
        if (src->FontData != data || (int)src->FontNo != font_no || strcmp(src->Name, tag) != 0) continue;
        ImFontAtlasFontDiscardBakes(font->OwnerAtlas, font, 0);
        IM_FREE((void*)src->GlyphExcludeRanges);
        src->GlyphExcludeRanges = (ImWchar*)ImMemdup(ranges, sizeof(ImWchar) * (size_t)(size + 1));
    }
}

// O lugar de uma fonte mesclada em `font` (os dados, a face no arquivo e o nome que fonts.zig põe
// nela), ou -1. A primeira é a fonte principal da face, que nunca sai.
static int larper_source_index(ImFont* font, const void* data, int font_no, const char* tag) {
    for (int i = 1; i < font->Sources.Size; i++) {
        const ImFontConfig* src = font->Sources[i];
        if (src->FontData == data && (int)src->FontNo == font_no && strcmp(src->Name, tag) == 0) return i;
    }
    return -1;
}

// O lugar (SourceIdx) de uma fonte mesclada em `font`, ou -1 se ela não está lá.
extern "C" int larper_font_source_slot(ImFont* font, const void* data, int font_no, const char* tag) {
    return larper_source_index(font, data, font_no, tag);
}

// As fontes de `font` (um bit por lugar) com alguma letra desenhada em algum tamanho vivo desde a
// última vez (o ImGui marca ao desenhar: ImFont::RenderText e RenderChar). `clear` zera as marcas.
extern "C" unsigned int larper_font_drawn_mask(ImFont* font, bool clear) {
    ImFontAtlasBuilder* builder = font->OwnerAtlas->Builder;
    if (builder == NULL) return 0;
    unsigned int mask = 0;
    for (int i = 0; i < builder->BakedPool.Size; i++) {
        ImFontBaked& baked = builder->BakedPool[i];
        if (baked.OwnerFont != font || baked.WantDestroy) continue;
        mask |= baked.LarperSourcesDrawn;
        if (clear) baked.LarperSourcesDrawn = 0;
    }
    return mask;
}

// Tira uma fonte mesclada de `font`: os tamanhos de letra dela saem (as letras voltam a ser
// geradas conforme aparecem, como depois de mesclar uma fonte) e a face do FreeType fecha. Os dados
// do arquivo continuam de quem mapeou (fonts.zig). Fora do intervalo NewFrame/Render.
extern "C" bool larper_font_source_remove(ImFont* font, const void* data, int font_no, const char* tag) {
    ImFontAtlas* atlas = font->OwnerAtlas;
    const int idx = larper_source_index(font, data, font_no, tag);
    if (idx < 0 || atlas->Locked) return false;
    ImFontConfig* src = font->Sources[idx];
    // Os dados de cada tamanho seguem a ordem das fontes: saem antes.
    ImFontAtlasFontDiscardBakes(atlas, font, 0);
    const ImFontLoader* loader = src->FontLoader ? src->FontLoader : atlas->FontLoader;
    if (loader && loader->FontSrcDestroy != NULL)
        loader->FontSrcDestroy(atlas, src);
    ImFontAtlasFontDestroySourceData(atlas, src);
    for (int i = 0; i < atlas->Sources.Size; i++)
        if (&atlas->Sources[i] == src) {
            atlas->Sources.erase(&atlas->Sources[i]);
            break;
        }
    ImFontAtlasBuildUpdatePointers(atlas);
    return true;
}

// Os tamanhos de letra no atlas (no máximo `cap`): o quadro do último uso de cada um em
// `last_used` (-1: já saindo; INT_MAX: travado, não sai) e o quadro de agora em `*frame`. Quem
// escolhe quais saem é ui/font_blocks.zig (`tamanhosQueSaem`). Devolve quantos lugares há.
extern "C" int larper_font_bakes(ImFontAtlas* atlas, int* last_used, int cap, int* frame) {
    ImFontAtlasBuilder* builder = atlas->Builder;
    *frame = builder ? builder->FrameCount : 0;
    if (builder == NULL) return 0;
    const int n = builder->BakedPool.Size < cap ? builder->BakedPool.Size : cap;
    for (int i = 0; i < n; i++) {
        const ImFontBaked& baked = builder->BakedPool[i];
        if (baked.WantDestroy) last_used[i] = -1;
        else if (baked.OwnerFont->Flags & ImFontFlags_LockBakedSizes) last_used[i] = 0x7fffffff;
        else last_used[i] = baked.LastUsedFrame;
    }
    return n;
}

// Um tamanho de letra sai: as letras dele e um tamanho do FreeType para cada fonte mesclada; o
// lugar no atlas volta a ser usado. O lugar dele no BakedPool só se fecha no próximo quadro,
// então os índices de `larper_font_bakes` continuam valendo. Fora do intervalo NewFrame/Render.
extern "C" void larper_font_bake_discard(ImFontAtlas* atlas, int i) {
    ImFontAtlasBuilder* builder = atlas->Builder;
    if (builder == NULL || atlas->Locked || i < 0 || i >= builder->BakedPool.Size) return;
    ImFontBaked* baked = &builder->BakedPool[i];
    if (baked->WantDestroy) return;
    ImFontAtlasBakedDiscard(atlas, baked->OwnerFont, baked);
}

// Alguma fonte de `font` desenha esta letra (sem cair no "?")? Respeita as faixas excluídas
// de cada fonte, ao contrário do IsGlyphInFont. Para o QA.
extern "C" bool larper_font_draws(ImFont* font, float size, unsigned int c) {
    return font->GetFontBaked(size)->FindGlyphNoFallback((ImWchar)c) != NULL;
}

// A caixa das letras de `s` desenhadas em (0, 0) no tamanho `size` (x0, y0, x1, y1 em
// `out`), com as mesmas contas do ImFont::RenderText. Cada fonte de emoji põe o desenho
// num lugar da linha (a do Windows fica mais larga e mais baixa que a do Linux): quem
// centraliza um emoji usa esta caixa, não a largura nem a altura da linha. Sem nenhuma
// letra visível, devolve false.
extern "C" bool larper_text_ink(ImFont* font, float size, const char* s, const char* e, float* out) {
    ImFontBaked* baked = font->GetFontBaked(size);
    if (baked == NULL || baked->Size <= 0.0f) return false;
    const float scale = size / baked->Size;
    float x = 0.0f;
    bool any = false;
    while (s < e) {
        unsigned int c = (unsigned char)*s;
        if (c < 0x80) s += 1;
        else s += ImTextCharFromUtf8(&c, s, e);
        if (c < 32) continue;
        const ImFontGlyph* g = baked->FindGlyph((ImWchar)c);
        if (g == NULL) continue;
        if (g->Visible) {
            const float x0 = x + g->X0 * scale, x1 = x + g->X1 * scale;
            const float y0 = g->Y0 * scale, y1 = g->Y1 * scale;
            if (!any) {
                out[0] = x0; out[1] = y0; out[2] = x1; out[3] = y1;
                any = true;
            } else {
                out[0] = ImMin(out[0], x0); out[1] = ImMin(out[1], y0);
                out[2] = ImMax(out[2], x1); out[3] = ImMax(out[3], y1);
            }
        }
        x += g->AdvanceX * scale;
    }
    return any;
}

// Onde o campo de texto ativo pôs o cursor neste quadro (ui/ime.zig): a conversão do IME
// de um campo que não é a caixa do chat aparece ali.
extern "C" bool larper_ime_pos(float* x, float* y, float* h) {
    const ImGuiPlatformImeData& ime = GImGui->PlatformImeData;
    if (!ime.WantVisible) return false;
    *x = ime.InputPos.x;
    *y = ime.InputPos.y;
    *h = ime.InputLineHeight;
    return true;
}

// QA: o texto do campo ativo como ele está na tela (com a conversão do IME dentro dele).
extern "C" const char* larper_input_active_text() {
    ImGuiContext& g = *GImGui;
    const ImGuiInputTextState& st = g.InputTextState;
    if (st.ID == 0 || st.ID != g.ActiveId || st.TextA.Data == NULL) return nullptr;
    return st.TextA.Data;
}

// O FreeType do atlas aloca pelas funções contadas de src/platform/mem_contas.c (Configurações →
// Desempenho mostra quanto ele tem). Antes de a primeira fonte entrar no atlas.
extern "C" void larper_freetype_set_alloc(void* (*alloc_func)(size_t, void*), void (*free_func)(void*, void*)) {
    ImGuiFreeType::SetAllocatorFunctions(alloc_func, free_func, nullptr);
}

// Onde a linha 0 do texto do campo ativo está na tela neste quadro (já com a rolagem de
// dentro dele): a correção ortográfica (ui/corretor.zig) desenha embaixo das palavras e acha
// a palavra sob o clique com as mesmas posições que o ImGui usou para o texto.
extern "C" bool larper_input_origin(float* x, float* y) {
    ImGuiContext& g = *GImGui;
    const ImGuiInputTextState& st = g.InputTextState;
    if (st.ID == 0 || st.ID != g.ActiveId || st.TextDrawList == NULL) return false;
    *x = st.TextDrawPos.x - st.TextDrawScroll.x;
    *y = st.TextDrawPos.y - st.TextDrawScroll.y;
    return true;
}

// --- Emoji de sequência (ui/emoji_lig.zig) ------------------------------------------------
// O ImGui desenha letra por letra e não junta as ligaduras da fonte de emoji: a tecla 2️⃣ (o
// dígito, FE0F, 20E3) e a bandeira 🇧🇷 (duas letras regionais) só existem na fonte como um
// desenho que a tabela GSUB troca pela sequência. Aqui uma face do FreeType só para isso (a
// mesma fonte do atlas, na memória que já está aberta): o número da letra, a tabela GSUB
// (a busca da ligadura é em ui/emoji_seq.zig) e o desenho colorido de uma letra.
#include <string.h>
#include <stddef.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_TRUETYPE_TABLES_H
#include FT_TRUETYPE_TAGS_H

static FT_Library larper_emoji_lib = NULL;

extern "C" void* larper_emoji_face_open(const void* data, long size, int index) {
    if (larper_emoji_lib == NULL && FT_Init_FreeType(&larper_emoji_lib) != 0) {
        larper_emoji_lib = NULL;
        return NULL;
    }
    FT_Face face = NULL;
    if (FT_New_Memory_Face(larper_emoji_lib, (const FT_Byte*)data, (FT_Long)size, index, &face) != 0) return NULL;
    return face;
}

extern "C" void larper_emoji_face_close(void* face) {
    if (face != NULL) FT_Done_Face((FT_Face)face);
}

extern "C" unsigned larper_emoji_glyph_index(void* face, unsigned cp) {
    return FT_Get_Char_Index((FT_Face)face, cp);
}

// O tamanho da tabela GSUB com `buf` NULL; senão copia até `cap` bytes. 0 = sem tabela.
extern "C" long larper_emoji_gsub(void* face, unsigned char* buf, long cap) {
    FT_ULong len = 0;
    if (FT_Load_Sfnt_Table((FT_Face)face, TTAG_GSUB, 0, NULL, &len) != 0) return 0;
    if (buf == NULL) return (long)len;
    if ((long)len > cap) return 0;
    if (FT_Load_Sfnt_Table((FT_Face)face, TTAG_GSUB, 0, buf, &len) != 0) return 0;
    return (long)len;
}

// Desenha a letra `gid` perto de `px` pixels e põe em `out` (RGBA, sem alfa pré-multiplicado,
// `out_w`×`out_h`, linha a linha) o desenho reduzido para caber, centrado. `colored` diz se
// veio em cores (CBDT, COLR); sem cor, o branco com a cobertura no alfa (quem desenha pinta
// com a cor do texto). Devolve false se não deu.
extern "C" bool larper_emoji_render(void* face_p, unsigned gid, int px, unsigned char* out, int out_w, int out_h, int* drawn_w, int* drawn_h, bool* colored) {
    FT_Face face = (FT_Face)face_p;
    if (face == NULL || gid == 0) return false;
    if (FT_IS_SCALABLE(face)) {
        if (FT_Set_Pixel_Sizes(face, 0, (FT_UInt)px) != 0) return false;
    } else if (face->num_fixed_sizes > 0) {
        // Fonte só de imagens (o CBDT do Noto): o menor tamanho dela que tem `px`, ou o maior.
        int best = -1;
        for (int i = 0; i < face->num_fixed_sizes; i++) {
            const int h = face->available_sizes[i].height;
            if (h >= px && (best < 0 || h < face->available_sizes[best].height)) best = i;
        }
        if (best < 0) {
            best = 0;
            for (int i = 1; i < face->num_fixed_sizes; i++)
                if (face->available_sizes[i].height > face->available_sizes[best].height) best = i;
        }
        if (FT_Select_Size(face, best) != 0) return false;
    } else return false;
    if (FT_Load_Glyph(face, gid, FT_LOAD_COLOR | FT_LOAD_DEFAULT) != 0) return false;
    FT_GlyphSlot slot = face->glyph;
    if (slot->format != FT_GLYPH_FORMAT_BITMAP && FT_Render_Glyph(slot, FT_RENDER_MODE_NORMAL) != 0) return false;
    const FT_Bitmap& bm = slot->bitmap;
    const int bw = (int)bm.width, bh = (int)bm.rows;
    if (bw <= 0 || bh <= 0) return false;
    const bool bgra = bm.pixel_mode == FT_PIXEL_MODE_BGRA;
    if (!bgra && bm.pixel_mode != FT_PIXEL_MODE_GRAY) return false;
    *colored = bgra;
    // Cabe em out_w×out_h sem deformar.
    float k = (float)out_w / (float)bw;
    if ((float)out_h / (float)bh < k) k = (float)out_h / (float)bh;
    if (k > 1.0f) k = 1.0f;
    const int dw = (int)((float)bw * k + 0.5f), dh = (int)((float)bh * k + 0.5f);
    if (dw <= 0 || dh <= 0) return false;
    const int ox = (out_w - dw) / 2, oy = (out_h - dh) / 2;
    memset(out, 0, (size_t)out_w * (size_t)out_h * 4);
    // Média da área de cada pixel de saída (reduz sem serrilhar).
    for (int y = 0; y < dh; y++) {
        const int sy0 = (int)((float)y / k), sy1 = ImMax(sy0 + 1, (int)((float)(y + 1) / k));
        for (int x = 0; x < dw; x++) {
            const int sx0 = (int)((float)x / k), sx1 = ImMax(sx0 + 1, (int)((float)(x + 1) / k));
            float r = 0, g = 0, b = 0, a = 0;
            int n = 0;
            for (int sy = sy0; sy < sy1 && sy < bh; sy++) {
                const unsigned char* row = bm.buffer + (ptrdiff_t)sy * bm.pitch;
                for (int sx = sx0; sx < sx1 && sx < bw; sx++) {
                    if (bgra) {
                        const unsigned char* p = row + sx * 4;
                        b += p[0]; g += p[1]; r += p[2]; a += p[3];
                    } else {
                        r += 255; g += 255; b += 255; a += row[sx];
                    }
                    n++;
                }
            }
            if (n == 0) continue;
            unsigned char* o = out + ((size_t)(oy + y) * (size_t)out_w + (size_t)(ox + x)) * 4;
            const float fa = a / (float)n;
            if (bgra) {
                // O BGRA do FreeType vem pré-multiplicado.
                const float inv = fa > 0.5f ? 255.0f / fa : 0.0f;
                o[0] = (unsigned char)ImMin(255.0f, r / (float)n * inv);
                o[1] = (unsigned char)ImMin(255.0f, g / (float)n * inv);
                o[2] = (unsigned char)ImMin(255.0f, b / (float)n * inv);
            } else {
                o[0] = o[1] = o[2] = 255;
            }
            o[3] = (unsigned char)fa;
        }
    }
    *drawn_w = dw;
    *drawn_h = dh;
    return true;
}

// --- As letras do texto de uma imagem editada (ui/editor_imagem.zig) ---------------------
//
// Um texto anotado entra no PNG no tamanho de verdade da imagem (numa foto grande, letras
// de mais de 100 pixels). Ele não passa pelo atlas: letras desse tamanho fariam o atlas
// crescer e ficar grande até o app fechar. Cada letra sai do FreeType, da mesma fonte que
// o ImGui escolheu para ela na tela (a principal ou uma reserva mesclada: japonês,
// símbolos, emoji), no tamanho pedido como o imgui_freetype.cpp pede.

struct LarperGlifo {
    int w, h, pitch, bgra;
    const unsigned char* buf;
    float x0, y0, avanco, escala;
};

struct LarperFaceTexto {
    const void* data;
    int no;
    FT_Face face;
};
static LarperFaceTexto larper_faces_texto[16];
static int larper_faces_texto_n = 0;

static FT_Face larper_face_texto(const ImFontConfig* src) {
    for (int i = 0; i < larper_faces_texto_n; i++)
        if (larper_faces_texto[i].data == src->FontData && larper_faces_texto[i].no == (int)src->FontNo) return larper_faces_texto[i].face;
    if (larper_faces_texto_n == 16 || src->FontData == NULL) return NULL;
    if (larper_emoji_lib == NULL && FT_Init_FreeType(&larper_emoji_lib) != 0) {
        larper_emoji_lib = NULL;
        return NULL;
    }
    FT_Face face = NULL;
    if (FT_New_Memory_Face(larper_emoji_lib, (const FT_Byte*)src->FontData, (FT_Long)src->FontDataSize, (FT_Long)src->FontNo, &face) != 0) return NULL;
    larper_faces_texto[larper_faces_texto_n++] = { src->FontData, (int)src->FontNo, face };
    return face;
}

// Põe a face no tamanho `px` da fonte `src` de `font` (FontBakedInit do imgui_freetype.cpp).
// Devolve a escala do desenho: 1, ou numa fonte só de imagens (o emoji colorido), a do
// tamanho dela até `px`.
static float larper_face_tamanho(ImFont* font, const ImFontConfig* src, FT_Face face, float px) {
    float size = px;
    const float ref = font->Sources[0]->SizePixels;
    if (src->MergeMode && src->SizePixels != 0.0f && ref != 0.0f) size *= src->SizePixels / ref;
    size *= src->ExtraSizeScale;
    const unsigned flags = src->FontLoaderFlags | font->OwnerAtlas->FontLoaderFlags;
    if (src->MergeMode && (flags & ImGuiFreeTypeLoaderFlags_LarperMatchEm)) {
        FT_Face main_face = larper_face_texto(font->Sources[0]);
        if (main_face != NULL && FT_IS_SCALABLE(face) && FT_IS_SCALABLE(main_face))
            size *= ((float)(face->ascender - face->descender) / face->units_per_EM) / ((float)(main_face->ascender - main_face->descender) / main_face->units_per_EM);
    }
    if (!FT_IS_SCALABLE(face) && FT_HAS_FIXED_SIZES(face) && face->num_fixed_sizes > 0) {
        int best = 0;
        for (int i = 1; i < face->num_fixed_sizes; i++)
            if (face->available_sizes[i].y_ppem > face->available_sizes[best].y_ppem) best = i;
        FT_Select_Size(face, best);
        const float strike = (float)face->available_sizes[best].y_ppem / 64.0f;
        return strike > 0.0f ? size / strike : 1.0f;
    }
    FT_Size_RequestRec req;
    req.type = (flags & ImGuiFreeTypeLoaderFlags_Bitmap) ? FT_SIZE_REQUEST_TYPE_NOMINAL : FT_SIZE_REQUEST_TYPE_REAL_DIM;
    req.width = 0;
    req.height = (FT_Long)(size * 64.0f);
    req.horiResolution = 0;
    req.vertResolution = 0;
    FT_Request_Size(face, &req);
    return 1.0f;
}

// A linha de base no tamanho `px` (o Ascent que o ImGui guarda, arredondado).
extern "C" float larper_glifo_ascent(ImFont* font, float px) {
    if (font->Sources.Size == 0) return px * 0.8f;
    const ImFontConfig* src = font->Sources[0];
    FT_Face face = larper_face_texto(src);
    if (face == NULL) return px * 0.8f;
    const float escala = larper_face_tamanho(font, src, face, px);
    return ImRoundSigned64((float)face->size->metrics.ascender / 64.0f * escala);
}

// A letra `cp` no tamanho `px` (`ascent`: de larper_glifo_ascent). `probe`: um tamanho em que
// o texto já está na tela, para perguntar ao ImGui de que fonte a letra vem sem pôr nada
// novo no atlas. O desenho em `out->buf` vale até a próxima letra.
extern "C" bool larper_glifo(ImFont* font, float probe, unsigned cp, float px, float ascent, LarperGlifo* out) {
    ImFontBaked* baked = font->GetFontBaked(probe);
    if (baked == NULL) return false;
    const ImFontGlyph* g = baked->FindGlyphNoFallback((ImWchar)cp);
    if (g == NULL) {
        cp = font->FallbackChar;
        g = baked->FindGlyph((ImWchar)cp);
    }
    if (g == NULL || (int)g->SourceIdx >= font->Sources.Size) return false;
    const ImFontConfig* src = font->Sources[g->SourceIdx];
    FT_Face face = larper_face_texto(src);
    if (face == NULL) return false;
    const float escala = larper_face_tamanho(font, src, face, px);
    const unsigned flags = src->FontLoaderFlags | font->OwnerAtlas->FontLoaderFlags;
    FT_Int32 load = FT_LOAD_DEFAULT | FT_LOAD_TARGET_LIGHT;
    if (flags & ImGuiFreeTypeLoaderFlags_LoadColor) load |= FT_LOAD_COLOR;
    if (FT_Load_Glyph(face, FT_Get_Char_Index(face, cp), load) != 0) return false;
    FT_GlyphSlot slot = face->glyph;
    if (slot->format != FT_GLYPH_FORMAT_BITMAP && FT_Render_Glyph(slot, FT_RENDER_MODE_NORMAL) != 0) return false;
    const FT_Bitmap& bm = slot->bitmap;
    const bool vazio = bm.width == 0 || bm.rows == 0;
    if (!vazio && bm.pixel_mode != FT_PIXEL_MODE_GRAY && bm.pixel_mode != FT_PIXEL_MODE_BGRA) return false;
    const float ref = font->Sources[0]->SizePixels;
    const float off = ref != 0.0f ? px / ref : 1.0f;
    out->w = vazio ? 0 : (int)bm.width;
    out->h = vazio ? 0 : (int)bm.rows;
    out->pitch = bm.pitch;
    out->bgra = bm.pixel_mode == FT_PIXEL_MODE_BGRA;
    out->buf = bm.buffer;
    out->escala = escala;
    out->x0 = (float)slot->bitmap_left * escala + ImFloor(src->GlyphOffset.x * off + 0.5f);
    out->y0 = -(float)slot->bitmap_top * escala + ImFloor(src->GlyphOffset.y * off + 0.5f) + ascent;
    out->avanco = (float)slot->advance.x / 64.0f * escala;
    return true;
}

// Fecha as faces abertas para o texto (a memória do FreeType volta).
extern "C" void larper_glifo_fim(void) {
    for (int i = 0; i < larper_faces_texto_n; i++) FT_Done_Face(larper_faces_texto[i].face);
    larper_faces_texto_n = 0;
}
// --- Legenda nos GIFs (ui/legenda_gif.zig) -------------------------------------------------
// As letras da legenda, desenhadas fora do atlas, no tamanho do GIF que sai. Cada chamada que
// desenha abre a própria biblioteca do FreeType (a thread que faz o GIF e a da interface
// nunca dividem uma), com as faces nos dados que ui/fonts.zig já deixou mapeados. Sem
// hinting: letras grandes, desenhadas uma vez. `engrossar`: o negrito de mentira (o contorno
// alargado) para a fonte que não é pesada, como a reserva do CJK.
#include FT_OUTLINE_H
#include <stdlib.h>
#include <math.h>

#define LARPER_TT_FACES 16
#define LARPER_TT_CACHE 512

struct LarperTTAdv {
    int face;
    unsigned gid;
    int px_key;
    float adv;
};

struct LarperTT {
    FT_Library lib;
    FT_Face faces[LARPER_TT_FACES];
    bool engrossar[LARPER_TT_FACES];
    int n;
    float px;
    int px_key;
    LarperTTAdv cache[LARPER_TT_CACHE];
    // A fonte de emoji (colorida), aberta na mesma biblioteca: uma thread, uma biblioteca.
    FT_Face emoji;
};

extern "C" void* larper_tt_novo() {
    LarperTT* t = (LarperTT*)calloc(1, sizeof(LarperTT));
    if (t == NULL) return NULL;
    if (FT_Init_FreeType(&t->lib) != 0) {
        free(t);
        return NULL;
    }
    for (int i = 0; i < LARPER_TT_CACHE; i++) t->cache[i].face = -1;
    return t;
}

extern "C" void larper_tt_fim(void* p) {
    LarperTT* t = (LarperTT*)p;
    if (t == NULL) return;
    for (int i = 0; i < t->n; i++) FT_Done_Face(t->faces[i]);
    if (t->emoji != NULL) FT_Done_Face(t->emoji);
    FT_Done_FreeType(t->lib);
    free(t);
}

// Mais uma face (a ordem é a da procura de cada letra). -1: não abriu ou não é de contorno.
extern "C" int larper_tt_face(void* p, const void* data, long size, int index, bool engrossar) {
    LarperTT* t = (LarperTT*)p;
    if (t == NULL || t->n >= LARPER_TT_FACES) return -1;
    FT_Face face = NULL;
    if (FT_New_Memory_Face(t->lib, (const FT_Byte*)data, (FT_Long)size, index, &face) != 0) return -1;
    if (!FT_IS_SCALABLE(face) || FT_HAS_COLOR(face)) {
        FT_Done_Face(face);
        return -1;
    }
    bool eng = engrossar && !(face->style_flags & FT_STYLE_FLAG_BOLD);
    if (eng) {
        TT_OS2* os2 = (TT_OS2*)FT_Get_Sfnt_Table(face, FT_SFNT_OS2);
        if (os2 != NULL && os2->usWeightClass >= 600) eng = false;
    }
    t->faces[t->n] = face;
    t->engrossar[t->n] = eng;
    t->px = 0;
    t->px_key = 0;
    return t->n++;
}

// A fonte dos emoji da legenda. A face que volta serve em larper_emoji_glyph_index, _gsub e
// _render, e fecha com a biblioteca (larper_tt_fim). NULL: não abriu.
extern "C" void* larper_tt_emoji(void* p, const void* data, long size, int index) {
    LarperTT* t = (LarperTT*)p;
    if (t == NULL) return NULL;
    if (t->emoji != NULL) return t->emoji;
    FT_Face face = NULL;
    if (FT_New_Memory_Face(t->lib, (const FT_Byte*)data, (FT_Long)size, index, &face) != 0) return NULL;
    t->emoji = face;
    return face;
}

extern "C" void larper_tt_tamanho(void* p, float px) {
    LarperTT* t = (LarperTT*)p;
    const int key = (int)(px * 64.0f + 0.5f);
    if (t->px_key == key && t->px > 0) return;
    for (int i = 0; i < t->n; i++) FT_Set_Char_Size(t->faces[i], 0, (FT_F26Dot6)key, 72, 72);
    t->px = px;
    t->px_key = key;
}

// A primeira face que tem a letra `cp` (e o número da letra nela), ou -1.
extern "C" int larper_tt_letra(void* p, unsigned cp, unsigned* gid) {
    LarperTT* t = (LarperTT*)p;
    for (int i = 0; i < t->n; i++) {
        const FT_UInt g = FT_Get_Char_Index(t->faces[i], cp);
        if (g != 0) {
            *gid = g;
            return i;
        }
    }
    return -1;
}

static float larper_tt_forca(const LarperTT* t) {
    // Em letras pequenas, o negrito forte borra os traços; suaviza abaixo de 20 px.
    if (t->px < 14.0f) return t->px * 0.015f;
    if (t->px < 22.0f) return t->px * 0.024f;
    return t->px * 0.032f;
}

// O avanço da letra no tamanho atual, em pixels (com cache para não recarregar o glifo).
extern "C" float larper_tt_avanco(void* p, int f, unsigned gid) {
    LarperTT* t = (LarperTT*)p;
    const unsigned h = ((unsigned)f * 2654435761u ^ gid * 40503u ^ (unsigned)t->px_key) & (LARPER_TT_CACHE - 1);
    LarperTTAdv* e = &t->cache[h];
    if (e->face == f && e->gid == gid && e->px_key == t->px_key) return e->adv;
    FT_Face face = t->faces[f];
    const FT_Int32 flags = (t->px < 22.0f ? (FT_LOAD_TARGET_LIGHT | FT_LOAD_NO_BITMAP) : (FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP));
    if (FT_Load_Glyph(face, gid, flags) != 0) return 0;
    const float adv = (float)face->glyph->advance.x / 64.0f + (t->engrossar[f] ? larper_tt_forca(t) : 0);
    e->face = f;
    e->gid = gid;
    e->px_key = t->px_key;
    e->adv = adv;
    return adv;
}

extern "C" float larper_tt_kern(void* p, int f, unsigned a, unsigned b) {
    LarperTT* t = (LarperTT*)p;
    FT_Face face = t->faces[f];
    if (!FT_HAS_KERNING(face)) return 0;
    FT_Vector v;
    if (FT_Get_Kerning(face, a, b, FT_KERNING_UNFITTED, &v) != 0) return 0;
    return (float)v.x / 64.0f;
}

// Subida e descida da primeira face no tamanho atual (sem arredondar), em pixels.
extern "C" void larper_tt_linha(void* p, float* asc, float* desc) {
    LarperTT* t = (LarperTT*)p;
    *asc = t->px * 0.8f;
    *desc = -t->px * 0.2f;
    if (t->n == 0) return;
    FT_Face face = t->faces[0];
    if (face->units_per_EM == 0) return;
    const float k = t->px / (float)face->units_per_EM;
    *asc = (float)face->ascender * k;
    *desc = (float)face->descender * k;
}

// Desenha a letra com a origem em (x, base) na cobertura `alfa` (um byte por pixel, w×h),
// ficando com o maior de cada pixel.
extern "C" bool larper_tt_desenha(void* p, int f, unsigned gid, float x, float base, unsigned char* alfa, int w, int h) {
    LarperTT* t = (LarperTT*)p;
    FT_Face face = t->faces[f];
    const FT_Int32 flags = (t->px < 22.0f ? (FT_LOAD_TARGET_LIGHT | FT_LOAD_NO_BITMAP) : (FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP));
    if (FT_Load_Glyph(face, gid, flags) != 0) return false;
    FT_GlyphSlot slot = face->glyph;
    if (slot->format != FT_GLYPH_FORMAT_OUTLINE) return false;
    if (t->engrossar[f]) FT_Outline_Embolden(&slot->outline, (FT_Pos)(larper_tt_forca(t) * 64.0f));
    const float fx = floorf(x);
    const float fy = floorf(base);
    FT_Outline_Translate(&slot->outline, (FT_Pos)((x - fx) * 64.0f), (FT_Pos)(-(base - fy) * 64.0f));
    if (FT_Render_Glyph(slot, FT_RENDER_MODE_NORMAL) != 0) return false;
    const FT_Bitmap& bm = slot->bitmap;
    if (bm.pixel_mode != FT_PIXEL_MODE_GRAY) return false;
    const int ox = (int)fx + slot->bitmap_left;
    const int oy = (int)fy - slot->bitmap_top;
    for (int y = 0; y < (int)bm.rows; y++) {
        const int ty = oy + y;
        if (ty < 0 || ty >= h) continue;
        const unsigned char* row = bm.buffer + (ptrdiff_t)y * bm.pitch;
        unsigned char* dst = alfa + (size_t)ty * (size_t)w;
        for (int xx = 0; xx < (int)bm.width; xx++) {
            const int tx = ox + xx;
            if (tx < 0 || tx >= w) continue;
            if (row[xx] > dst[tx]) dst[tx] = row[xx];
        }
    }
    return true;
}
