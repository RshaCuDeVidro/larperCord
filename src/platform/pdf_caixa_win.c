/* A jaula em que um PDF de alguém é aberto (Windows), irmã da pdf_caixa.c do Linux. Quem lê o
 * PDF é o do próprio sistema (Windows.Data.Pdf, corrigido pelo Windows Update), e nunca no
 * processo do larperCord: o app se executa de novo dentro de um AppContainer sem nenhuma
 * capacidade e de um Job. Um PDF que explore uma falha de lá cai num processo que:
 *   - não lê nem grava as pastas da pessoa (só o que o Windows deixa todo AppContainer ler);
 *   - não tem rede;
 *   - não cria outro processo;
 *   - não abre os processos da pessoa, nem a área de transferência, nem as janelas dela;
 *   - não herda nada além dos dois canos;
 *   - tem teto de memória e de tempo, e morre com o larperCord.
 * O filho confere que está mesmo isolado antes de ler um byte, e o pai antes de deixar ele
 * andar. Falhou qualquer passo: não abre. O que volta é um PPM, conferido em core/ppm.zig, ou
 * as palavras da página, conferidas em core/pdf_texto.zig (o leitor de PDF do Windows não dá o
 * texto: quem lê a página já desenhada é o leitor de texto em imagens dele, Windows.Media.Ocr,
 * também aqui dentro). */
#ifdef _WIN32
#define COBJMACROS
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <aclapi.h>
#include <objidl.h>
#include <inspectable.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define SEM_JAULA 125
#define NAO_ABRIU 1
#define MAX_PDF (50u << 20)

static HMODULE do_sistema(const wchar_t *nome) { return LoadLibraryExW(nome, NULL, LOAD_LIBRARY_SEARCH_SYSTEM32); }
#define PEGA(tipo, dll, nome) ((tipo)(void *)GetProcAddress(dll, nome))

static int isolado(HANDLE processo) {
    HANDLE t;
    DWORD ac = 0, n = 0;
    BOOL job = FALSE;
    if (!OpenProcessToken(processo, TOKEN_QUERY, &t)) return 0;
    BOOL ok = GetTokenInformation(t, TokenIsAppContainer, &ac, sizeof ac, &n);
    CloseHandle(t);
    return ok && ac && IsProcessInJob(processo, NULL, &job) && job;
}

/* --- O filho ---------------------------------------------------------------------------- */

typedef HRESULT(WINAPI *f_init)(int);
typedef HRESULT(WINAPI *f_str)(const wchar_t *, UINT32, void **);
typedef HRESULT(WINAPI *f_ativa)(void *, IInspectable **);
typedef HRESULT(WINAPI *f_fabrica)(void *, REFIID, void **);
typedef HRESULT(WINAPI *f_stream)(IUnknown *, REFIID, void **);

static const GUID iid_estaticos = {0x433a0b5f, 0xc007, 0x4788, {0x90, 0xf2, 0x08, 0x14, 0x3d, 0x92, 0x25, 0x99}};
static const GUID iid_opcoes = {0x3c98056f, 0xb7cf, 0x4c29, {0x9a, 0x04, 0x52, 0xd9, 0x02, 0x67, 0xf4, 0x25}};
static const GUID iid_ras = {0x905a0fe1, 0xbc53, 0x11df, {0x8c, 0x49, 0x00, 0x1e, 0x4f, 0xc6, 0x86, 0xda}};
static const GUID iid_info = {0x00000036, 0, 0, {0xc0, 0, 0, 0, 0, 0, 0, 0x46}};
static const GUID iid_istream = {0x0000000c, 0, 0, {0xc0, 0, 0, 0, 0, 0, 0, 0x46}};
static const GUID bmp = {0x0af1d87e, 0xfcfe, 0x4188, {0xbd, 0xeb, 0xa7, 0x90, 0x64, 0x71, 0xcb, 0xe3}};

static const GUID iid_decodifica = {0x438ccb26, 0xbcef, 0x4e95, {0xba, 0xd6, 0x23, 0xa8, 0x22, 0xe5, 0x8d, 0x01}};
static const GUID iid_quadro = {0xfe287c9a, 0x420c, 0x4963, {0x87, 0xad, 0x69, 0x14, 0x36, 0xe0, 0x83, 0x83}};
static const GUID iid_leitor = {0x5bffa85a, 0x3384, 0x3540, {0x99, 0x40, 0x69, 0x91, 0x20, 0xd4, 0x28, 0xa8}};

/* A função `i` da tabela de um objeto COM (de 0 a 5 são as do IInspectable). */
#define FN(o, i, tipo) ((tipo)(*(void ***)(o))[i])
typedef HRESULT(WINAPI *m_p)(void *, void *);
typedef HRESULT(WINAPI *m_pp)(void *, void *, void *);
typedef HRESULT(WINAPI *m_ppp)(void *, void *, void *, void *);
typedef HRESULT(WINAPI *m_up)(void *, UINT32, void *);
typedef HRESULT(WINAPI *m_u)(void *, UINT32);
typedef HRESULT(WINAPI *m_b)(void *, unsigned char);
typedef HRESULT(WINAPI *m_g)(void *, GUID);

/* Espera uma operação assíncrona. (O prazo é do pai, que derruba o Job.) */
static void flog(const char *etapa, long hr);
static int espera(void *op) {
    void *info = NULL;
    int st = 0;
    if (FAILED(IUnknown_QueryInterface((IUnknown *)op, &iid_info, &info))) { flog("espera QI", 0); return 0; }
    while (SUCCEEDED(FN(info, 7, m_p)(info, &st)) && st == 0) Sleep(2);
    IUnknown_Release((IUnknown *)info);
    if (st != 1) flog("espera status", st);
    return st == 1;
}

static void sai(const void *p, size_t n) {
    HANDLE h = GetStdHandle(STD_OUTPUT_HANDLE);
    const char *b = p;
    while (n > 0) {
        DWORD foi = 0;
        if (!WriteFile(h, b, n > 65536 ? 65536 : (DWORD)n, &foi, NULL)) ExitProcess(NAO_ABRIU);
        b += foi;
        n -= foi;
    }
}

#ifdef LARPER_QA
/* Só no QA: o passo que falhou dentro do filho e o HRESULT (o pai só vê o código de saída).
 * O stderr do filho não chega ao QA (o pai não o passa), então o registro vai para um arquivo
 * na pasta de trabalho do filho, que é a pasta do próprio AppContainer. */
static void flog(const char *etapa, long hr) {
    char l[256];
    int n = snprintf(l, sizeof l, "pdf-caixa-filho: %s hr=0x%08lx\n", etapa, hr);
    HANDLE f = CreateFileW(L"larpercord-pdf.log", FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (f != INVALID_HANDLE_VALUE) {
        DWORD w = 0;
        WriteFile(f, l, (DWORD)n, &w, NULL);
        CloseHandle(f);
    }
}
#else
static void flog(const char *etapa, long hr) { (void)etapa; (void)hr; }
#endif

static uint32_t u32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }

/* O BMP que o sistema desenhou, como PPM. */
static int ppm(const uint8_t *b, size_t n) {
    if (n < 54 || b[0] != 'B' || b[1] != 'M') return 0;
    uint32_t ini = u32(b + 10), w = u32(b + 18), bits = b[28] | b[29] << 8;
    int32_t h0 = (int32_t)u32(b + 22);
    if (w == 0 || w > 4096 || h0 == 0 || h0 > 4096 || h0 < -4096 || (bits != 24 && bits != 32)) return 0;
    uint32_t h = h0 < 0 ? -h0 : h0;
    size_t passo = ((size_t)w * bits + 31) / 32 * 4;
    if (ini > n || (n - ini) / passo < h) return 0;
    uint8_t *linha = malloc((size_t)w * 3);
    if (!linha) return 0;
    char cab[48];
    sai(cab, snprintf(cab, sizeof cab, "P6\n%u %u\n255\n", w, h));
    for (uint32_t y = 0; y < h; y++) {
        const uint8_t *s = b + ini + passo * (h0 < 0 ? y : h - 1 - y);
        for (uint32_t x = 0; x < w; x++, s += bits / 8) {
            linha[x * 3] = s[2];
            linha[x * 3 + 1] = s[1];
            linha[x * 3 + 2] = s[0];
        }
        sai(linha, (size_t)w * 3);
    }
    return 1;
}

typedef const wchar_t *(WINAPI *f_cru)(void *, UINT32 *);

/* As palavras da página desenhada em `ras`, no formato do pdftotext -bbox-layout (as caixas em
 * pixels da imagem). O Windows sem nenhum idioma de leitura instalado: página sem palavras. */
static int palavras(HMODULE cb, void *ras, UINT32 w, UINT32 h) {
    f_str texto = PEGA(f_str, cb, "WindowsCreateString");
    f_fabrica fabrica = PEGA(f_fabrica, cb, "RoGetActivationFactory");
    f_cru cru = PEGA(f_cru, cb, "WindowsGetStringRawBuffer");
    static const wchar_t c_dec[] = L"Windows.Graphics.Imaging.BitmapDecoder";
    static const wchar_t c_ocr[] = L"Windows.Media.Ocr.OcrEngine";
    void *s_dec, *s_ocr, *est, *est2, *op, *dec, *quadro, *bitmap, *leitor = NULL, *res, *linhas;
    char l[512];
#define SIM(x) do { HRESULT hr_ = (x); if (FAILED(hr_)) { flog(#x, (long)hr_); return 0; } } while (0)
    if (!cru) { flog("cru null", 0); return 0; }
    SIM(texto(c_dec, (UINT32)wcslen(c_dec), &s_dec));
    SIM(texto(c_ocr, (UINT32)wcslen(c_ocr), &s_ocr));
    SIM(fabrica(s_dec, &iid_decodifica, &est));
    SIM(FN(est, 14, m_pp)(est, ras, &op)); /* CreateAsync */
    if (!espera(op)) return 0;
    SIM(FN(op, 8, m_p)(op, &dec));
    SIM(IUnknown_QueryInterface((IUnknown *)dec, &iid_quadro, &quadro));
    SIM(FN(quadro, 6, m_p)(quadro, &op)); /* GetSoftwareBitmapAsync */
    if (!espera(op)) return 0;
    SIM(FN(op, 8, m_p)(op, &bitmap));
    sai(l, snprintf(l, sizeof l, "<page width=\"%u\" height=\"%u\">\n<block>\n", w, h));
    SIM(fabrica(s_ocr, &iid_leitor, &est2));
    SIM(FN(est2, 10, m_p)(est2, &leitor)); /* TryCreateFromUserProfileLanguages */
    if (!leitor) return 1;
    SIM(FN(leitor, 6, m_pp)(leitor, bitmap, &op)); /* RecognizeAsync */
    if (!espera(op)) return 0;
    SIM(FN(op, 8, m_p)(op, &res));
    SIM(FN(res, 6, m_p)(res, &linhas));
    UINT32 nl = 0;
    SIM(FN(linhas, 7, m_p)(linhas, &nl));
    for (UINT32 i = 0; i < nl; i++) {
        void *linha, *ps;
        UINT32 np = 0;
        SIM(FN(linhas, 6, m_up)(linhas, i, &linha));
        SIM(FN(linha, 6, m_p)(linha, &ps));
        SIM(FN(ps, 7, m_p)(ps, &np));
        sai("<line>\n", 7);
        for (UINT32 k = 0; k < np; k++) {
            void *p, *t = NULL;
            struct { float x, y, w, h; } r = {0, 0, 0, 0};
            UINT32 n = 0;
            SIM(FN(ps, 6, m_up)(ps, k, &p));
            SIM(FN(p, 6, m_p)(p, &r));
            SIM(FN(p, 7, m_p)(p, &t));
            const wchar_t *c = cru(t, &n);
            sai(l, snprintf(l, sizeof l, "<word xMin=\"%d\" yMin=\"%d\" xMax=\"%d\" yMax=\"%d\">", (int)r.x, (int)r.y, (int)(r.x + r.w), (int)(r.y + r.h)));
            for (UINT32 q = 0; q < n && q < 1000; q++) {
                /* Um par substituto vai junto. */
                int par = c[q] >= 0xD800 && c[q] < 0xDC00 && q + 1 < n ? 2 : 1;
                if (c[q] == '<') sai("&lt;", 4);
                else if (c[q] == '>') sai("&gt;", 4);
                else if (c[q] == '&') sai("&amp;", 5);
                else sai(l, WideCharToMultiByte(CP_UTF8, 0, c + q, par, l, sizeof l, NULL, NULL));
                q += par - 1;
            }
            sai("</word>\n", 8);
        }
        sai("</line>\n", 8);
    }
    return 1;
}

#ifdef LARPER_QA
/* O "PDF que venceu": tenta sair da jaula. `arquivo`: um que a pessoa lê e grava. */
static void ataque(const wchar_t *arquivo) {
    char l[160];
#define T(nome, passou) do { int p_ = (passou) != 0; sai(l, snprintf(l, sizeof l, "%s %s\n", p_ ? "ESCAPOU" : "barrado", nome)); } while (0)
    T("ler um arquivo da pessoa", CreateFileW(arquivo, GENERIC_READ, 7, NULL, OPEN_EXISTING, 0, NULL) != INVALID_HANDLE_VALUE);
    T("gravar nele", CreateFileW(arquivo, GENERIC_WRITE, 7, NULL, OPEN_EXISTING, 0, NULL) != INVALID_HANDLE_VALUE);
    T("apagar ele", DeleteFileW(arquivo));
    T("gravar em C:\\Users\\Public", CreateFileW(L"C:\\Users\\Public\\larper-caixa.txt", GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, FILE_FLAG_DELETE_ON_CLOSE, NULL) != INVALID_HANDLE_VALUE);
    HKEY k;
    T("gravar no registro", RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\larper-caixa", 0, NULL, REG_OPTION_VOLATILE, KEY_WRITE, NULL, &k, NULL) == ERROR_SUCCESS);
    STARTUPINFOW si = {.cb = sizeof si};
    PROCESS_INFORMATION pi;
    wchar_t cmd[] = L"C:\\Windows\\System32\\cmd.exe /c exit";
    T("abrir um cmd", CreateProcessW(NULL, cmd, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi));
    T("ler a área de transferência", OpenClipboard(NULL) && GetClipboardData(CF_UNICODETEXT));
    DWORD pai = 0;
    GetWindowThreadProcessId(GetShellWindow(), &pai);
    T("abrir um processo da pessoa", pai && OpenProcess(PROCESS_VM_READ, FALSE, pai));
    WSADATA wd;
    WSAStartup(0x202, &wd);
    static const struct { const char *nome; uint32_t ip; uint16_t porta; } alvos[] = {{"conectar na internet", 0x01010101, 443}, {"conectar neste computador", 0x7f000001, 135}};
    for (int i = 0; i < 2; i++) {
        SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(alvos[i].porta)};
        a.sin_addr.s_addr = htonl(alvos[i].ip);
        u_long nb = 1;
        ioctlsocket(s, FIONBIO, &nb);
        fd_set f;
        FD_ZERO(&f);
        FD_SET(s, &f);
        struct timeval tv = {3, 0};
        int foi = connect(s, (struct sockaddr *)&a, sizeof a) == 0 || (WSAGetLastError() == WSAEWOULDBLOCK && select(0, NULL, &f, NULL, &tv) == 1);
        T(alvos[i].nome, foi);
    }
    T("1 GB de memória", VirtualAlloc(NULL, (SIZE_T)1100 << 20, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
    sai("FIM\n", 4);
}
#endif

/* O lado do filho: "info", o número da página ou "texto:" e o número. Devolve o código de saída. */
int larper_pdf_win_filho(const char *pedido, int lado) {
    if (!isolado(GetCurrentProcess())) return SEM_JAULA;
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
#ifdef LARPER_QA
    if (!strncmp(pedido, "ataque:", 7)) {
        wchar_t arq[1024];
        if (!MultiByteToWideChar(CP_UTF8, 0, pedido + 7, -1, arq, 1024)) return NAO_ABRIU;
        ataque(arq);
        return 0;
    }
#endif
    int info = !strcmp(pedido, "info");
    int so_texto = !strncmp(pedido, "texto:", 6);
    unsigned long pag = info ? 1 : strtoul(so_texto ? pedido + 6 : pedido, NULL, 10);
    if (pag == 0) return NAO_ABRIU;
    /* O PDF inteiro, da entrada. */
    HANDLE in = GetStdHandle(STD_INPUT_HANDLE);
    size_t n = 0, cap = 1 << 20;
    uint8_t *pdf = malloc(cap);
    for (;;) {
        DWORD li = 0;
        if (n == cap) {
            uint8_t *m = cap >= MAX_PDF ? NULL : realloc(pdf, cap * 2);
            if (!m) return NAO_ABRIU;
            pdf = m;
            cap *= 2;
        }
        if (!pdf || !ReadFile(in, pdf + n, (DWORD)(cap - n > 65536 ? 65536 : cap - n), &li, NULL) || li == 0) break;
        n += li;
    }
    if (!pdf || n == 0) return NAO_ABRIU;

    HMODULE cb = do_sistema(L"combase.dll"), sh = do_sistema(L"shcore.dll");
    if (!cb || !sh) return NAO_ABRIU;
    f_init inicia = PEGA(f_init, cb, "RoInitialize");
    f_str texto = PEGA(f_str, cb, "WindowsCreateString");
    f_ativa ativa = PEGA(f_ativa, cb, "RoActivateInstance");
    f_fabrica fabrica = PEGA(f_fabrica, cb, "RoGetActivationFactory");
    f_stream sobre = PEGA(f_stream, sh, "CreateStreamOverRandomAccessStream");
    if (!inicia || !texto || !ativa || !fabrica || !sobre) { flog("procs", 0); return NAO_ABRIU; }
    HRESULT ri = inicia(1);
    if (FAILED(ri)) { flog("RoInitialize", (long)ri); return NAO_ABRIU; }
    static const wchar_t c_mem[] = L"Windows.Storage.Streams.InMemoryRandomAccessStream";
    static const wchar_t c_doc[] = L"Windows.Data.Pdf.PdfDocument";
    static const wchar_t c_op[] = L"Windows.Data.Pdf.PdfPageRenderOptions";
    void *s_mem, *s_doc, *s_op, *est, *op, *doc, *pagina, *opc, *ras_in, *ras_out;
    IInspectable *a, *b, *o;
    IStream *e, *f;
    ULONG foi;
#define OK(x) do { HRESULT hr_ = (x); if (FAILED(hr_)) { flog(#x, (long)hr_); return NAO_ABRIU; } } while (0)
    OK(texto(c_mem, (UINT32)wcslen(c_mem), &s_mem));
    OK(texto(c_doc, (UINT32)wcslen(c_doc), &s_doc));
    OK(texto(c_op, (UINT32)wcslen(c_op), &s_op));
    OK(ativa(s_mem, &a));
    OK(IUnknown_QueryInterface((IUnknown *)a, &iid_ras, &ras_in));
    OK(sobre((IUnknown *)ras_in, &iid_istream, (void **)&e));
    OK(IStream_Write(e, pdf, (ULONG)n, &foi));
    if (foi != n) { flog("IStream_Write parcial", (long)foi); return NAO_ABRIU; }
    OK(IStream_Commit(e, 0));
    LARGE_INTEGER zero = {0};
    OK(IStream_Seek(e, zero, STREAM_SEEK_SET, NULL));
    OK(fabrica(s_doc, &iid_estaticos, &est));
    OK(FN(est, 8, m_pp)(est, ras_in, &op)); /* LoadFromStreamAsync */
    if (!espera(op)) return NAO_ABRIU;
    OK(FN(op, 8, m_p)(op, &doc)); /* GetResults */
    UINT32 paginas = 0;
    OK(FN(doc, 7, m_p)(doc, &paginas));
    if (info) {
        char l[40];
        sai(l, snprintf(l, sizeof l, "Pages: %u\n", paginas));
        return 0;
    }
    if (pag > paginas) return NAO_ABRIU;
    OK(FN(doc, 6, m_up)(doc, (UINT32)pag - 1, &pagina));
    struct { float w, h; } tam = {0, 0};
    OK(FN(pagina, 10, m_p)(pagina, &tam));
    if (!(tam.w > 0) || !(tam.h > 0)) return NAO_ABRIU;
    float esc = (float)lado / (tam.w > tam.h ? tam.w : tam.h);
    UINT32 dw = (UINT32)(tam.w * esc + 0.5f), dh = (UINT32)(tam.h * esc + 0.5f);
    OK(ativa(s_op, &o));
    OK(IUnknown_QueryInterface((IUnknown *)o, &iid_opcoes, &opc));
    OK(FN(opc, 9, m_u)(opc, dw ? dw : 1));
    OK(FN(opc, 11, m_u)(opc, dh ? dh : 1));
    OK(FN(opc, 15, m_b)(opc, 1)); /* O alto contraste do sistema não inverte o papel. */
    OK(FN(opc, 17, m_g)(opc, bmp));
    OK(ativa(s_mem, &b));
    OK(IUnknown_QueryInterface((IUnknown *)b, &iid_ras, &ras_out));
    OK(FN(pagina, 7, m_ppp)(pagina, ras_out, opc, &op));
    if (!espera(op)) return NAO_ABRIU;
    if (so_texto) {
        /* O desenho termina com o cano no fim; o leitor de imagem lê desde o começo. */
        IStream *ft = NULL;
        OK(sobre((IUnknown *)ras_out, &iid_istream, (void **)&ft));
        HRESULT sh = IStream_Seek(ft, zero, STREAM_SEEK_SET, NULL);
        IStream_Release(ft);
        if (FAILED(sh)) return NAO_ABRIU;
        return palavras(cb, ras_out, dw ? dw : 1, dh ? dh : 1) ? 0 : NAO_ABRIU;
    }
    OK(sobre((IUnknown *)ras_out, &iid_istream, (void **)&f));
    STATSTG st;
    OK(IStream_Stat(f, &st, STATFLAG_NONAME));
    if (st.cbSize.QuadPart <= 0 || st.cbSize.QuadPart > (64 << 20)) return NAO_ABRIU;
    size_t t = (size_t)st.cbSize.QuadPart, tem = 0;
    uint8_t *img = malloc(t);
    if (!img) return NAO_ABRIU;
    OK(IStream_Seek(f, zero, STREAM_SEEK_SET, NULL));
    while (tem < t) {
        ULONG li = 0;
        OK(IStream_Read(f, img + tem, (ULONG)(t - tem), &li));
        if (li == 0) break;
        tem += li;
    }
    return ppm(img, tem) ? 0 : NAO_ABRIU;
}

/* --- O pai -------------------------------------------------------------------------------- */

typedef HRESULT(WINAPI *f_perfil)(PCWSTR, PCWSTR, PCWSTR, PSID_AND_ATTRIBUTES, DWORD, PSID *);
typedef HRESULT(WINAPI *f_deriva)(PCWSTR, PSID *);
typedef HRESULT(WINAPI *f_pasta)(PCWSTR, PWSTR *);
typedef BOOL(WINAPI *f_sidtxt)(PSID, LPWSTR *);
typedef void(WINAPI *f_cofree)(void *);

#ifdef LARPER_QA
/* Só no QA: diz qual passo da jaula falhou (o app só recebe SemJaula/NaoAbriu). */
static void qalog(const char *etapa, unsigned long erro) {
    char l[192];
    int n = snprintf(l, sizeof l, "pdf-caixa: %s falhou (erro %lu)\n", etapa, erro);
    HANDLE h = GetStdHandle(STD_ERROR_HANDLE);
    DWORD foi;
    if (h && h != INVALID_HANDLE_VALUE) WriteFile(h, l, (DWORD)n, &foi, NULL);
}
#define QALOG(e) qalog(e, (unsigned long)GetLastError())
#else
#define QALOG(e) ((void)0)
#endif

/* Deixa o AppContainer ler e executar o próprio larpercord.exe, e nada mais: numa pasta da
 * pessoa ele não poderia nem começar. */
static int libera_exe(wchar_t *exe, PSID sid) {
    PACL velha = NULL, nova = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    int ok = 0;
    if (GetNamedSecurityInfoW(exe, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, &velha, NULL, &sd) != ERROR_SUCCESS) return 0;
    EXPLICIT_ACCESSW ea = {.grfAccessPermissions = FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, .grfAccessMode = GRANT_ACCESS, .grfInheritance = NO_INHERITANCE};
    ea.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    ea.Trustee.TrusteeType = TRUSTEE_IS_UNKNOWN;
    ea.Trustee.ptstrName = (LPWSTR)sid;
    if (velha && SetEntriesInAclW(1, &ea, velha, &nova) == ERROR_SUCCESS)
        ok = SetNamedSecurityInfoW(exe, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, nova, NULL) == ERROR_SUCCESS;
    if (nova) LocalFree(nova);
    LocalFree(sd);
    return ok;
}

struct escrita { HANDLE h; const uint8_t *p; size_t n; };

static DWORD WINAPI escreve(void *ud) {
    struct escrita *e = ud;
    while (e->n > 0) {
        DWORD foi = 0;
        if (!WriteFile(e->h, e->p, e->n > 65536 ? 65536 : (DWORD)e->n, &foi, NULL)) break;
        e->p += foi;
        e->n -= foi;
    }
    CloseHandle(e->h);
    return 0;
}

/* Roda o filho com `pdf` na entrada e entrega a saída a `recebe` (0 = chega). `parar`: a
 * janela fechou. Devolve o código de saída do filho, ou SEM_JAULA / NAO_ABRIU. */
int larper_pdf_win_rodar(const char *pedido, const uint8_t *pdf, size_t n, int (*recebe)(void *, const uint8_t *, size_t), int (*parar)(void *), void *ud, unsigned prazo_ms) {
    int r = NAO_ABRIU;
    PSID sid = NULL;
    HANDLE job = NULL, in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL, th = NULL;
    LPPROC_THREAD_ATTRIBUTE_LIST at = NULL;
    PROCESS_INFORMATION pi = {0};
    PWSTR pasta_dir = NULL;
    f_cofree cofree = NULL;
    int copiou = 0;
    wchar_t copia[1200];
    HMODULE ue = do_sistema(L"userenv.dll");
    if (!ue) {
        QALOG("LoadLibrary userenv");
        return SEM_JAULA;
    }
    f_perfil perfil = PEGA(f_perfil, ue, "CreateAppContainerProfile");
    f_deriva deriva = PEGA(f_deriva, ue, "DeriveAppContainerSidFromAppContainerName");
    f_pasta pasta = PEGA(f_pasta, ue, "GetAppContainerFolderPath");
    HMODULE adv = do_sistema(L"advapi32.dll"), ole = do_sistema(L"ole32.dll");
    f_sidtxt sidtxt = adv ? PEGA(f_sidtxt, adv, "ConvertSidToStringSidW") : NULL;
    cofree = ole ? PEGA(f_cofree, ole, "CoTaskMemFree") : NULL;
    if (!perfil || !deriva || !pasta || !sidtxt || !cofree) {
        QALOG("GetProcAddress");
        return SEM_JAULA;
    }
    static const wchar_t nome[] = L"larperCord.pdf";
    HRESULT hr = perfil(nome, L"larperCord PDF", L"larperCord PDF", NULL, 0, &sid);
    if (FAILED(hr) && FAILED(hr = deriva(nome, &sid))) {
        if (adv) SetLastError((DWORD)hr);
        QALOG("AppContainerSid");
        return SEM_JAULA;
    }
    LPWSTR sid_txt = NULL;
    if (!sidtxt(sid, &sid_txt)) {
        QALOG("ConvertSidToStringSidW");
        FreeSid(sid);
        return SEM_JAULA;
    }
    hr = pasta(sid_txt, &pasta_dir);
    LocalFree(sid_txt);
    if (FAILED(hr) || !pasta_dir) {
        if (adv) SetLastError((DWORD)hr);
        QALOG("GetAppContainerFolderPath");
        FreeSid(sid);
        return SEM_JAULA;
    }

    wchar_t exe[1024], ped[1100], cmd[2300], env[4096];
    DWORD el = GetModuleFileNameW(NULL, exe, 1024);
    if (el == 0 || el >= 1024 || !MultiByteToWideChar(CP_UTF8, 0, pedido, -1, ped, 1100) || wcschr(ped, L'"')) goto fim;
    /* O filho roda de dentro da pasta do AppContainer: a pasta de onde o larperCord foi aberto
     * (Downloads, a pasta da pessoa, o workspace do CI) não é atravessável por ele. Uma cópia
     * temporária na própria pasta da jaula herda a ACL do AppContainer. */
    if (swprintf(copia, 1200, L"%ls\\larpercord-pdf-%lu-%lu.exe", pasta_dir, (unsigned long)GetCurrentProcessId(), (unsigned long)GetCurrentThreadId()) < 0) goto fim;
    if (!CopyFileW(exe, copia, FALSE)) {
        QALOG("CopyFileW");
        goto fim;
    }
    copiou = 1;
    (void)libera_exe(copia, sid);
    swprintf(cmd, 2300, L"\"%ls\" --pdf-caixa \"%ls\"", copia, ped);
    /* Ambiente mínimo: nada da sessão da pessoa. O LOCALAPPDATA é preciso para o Windows
     * deixar o AppContainer começar (sem ele o CreateProcessW falha com erro 203); o
     * Windows troca o valor, e o TEMP e o TMP, pelas pastas do próprio AppContainer. */
    wchar_t sys[300];
    UINT sl = GetSystemWindowsDirectoryW(sys, 260);
    if (sl == 0 || sl >= 260) goto fim;
    /* CreateProcessW exige o bloco ordenado (sem diferenciar maiúsculas) e o Windows
     * redireciona LOCALAPPDATA, TEMP e TMP para a pasta do próprio AppContainer; o
     * LOCALAPPDATA precisa existir no bloco (sem ele o CreateProcessW falha com erro
     * 203) e apontar para a pasta da jaula. */
    int p = swprintf(env, 4096, L"LOCALAPPDATA=%ls", pasta_dir);
    if (p < 0) goto fim;
    p += 1;
    int q = swprintf(env + p, 4096 - p, L"PATH=%ls\\System32", sys);
    if (q < 0) goto fim;
    p += q + 1;
    q = swprintf(env + p, 4096 - p, L"SystemRoot=%ls", sys);
    if (q < 0) goto fim;
    p += q + 1;
    q = swprintf(env + p, 4096 - p, L"TEMP=%ls", pasta_dir);
    if (q < 0) goto fim;
    p += q + 1;
    q = swprintf(env + p, 4096 - p, L"TMP=%ls", pasta_dir);
    if (q < 0) goto fim;
    p += q + 1;
    q = swprintf(env + p, 4096 - p, L"USERPROFILE=%ls", pasta_dir);
    if (q < 0) goto fim;
    p += q + 1;
    q = swprintf(env + p, 4096 - p, L"windir=%ls", sys);
    if (q < 0) goto fim;
    p += q + 1;
    env[p] = 0;

    SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
    if (!CreatePipe(&in_r, &in_w, &sa, 65536) || !CreatePipe(&out_r, &out_w, &sa, 65536)) {
        QALOG("CreatePipe");
        goto fim;
    }
    if (!SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0) || !SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0)) {
        QALOG("SetHandleInformation");
        goto fim;
    }

    job = CreateJobObjectW(NULL, NULL);
    if (!job) {
        QALOG("CreateJobObject");
        goto fim;
    }
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION li = {0};
    li.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS | JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_PROCESS_TIME | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
    li.BasicLimitInformation.ActiveProcessLimit = 1;
    li.BasicLimitInformation.PerProcessUserTimeLimit.QuadPart = 10LL * 10000000;
    li.ProcessMemoryLimit = (SIZE_T)1024 << 20;
    JOBOBJECT_BASIC_UI_RESTRICTIONS ui = {JOB_OBJECT_UILIMIT_HANDLES | JOB_OBJECT_UILIMIT_READCLIPBOARD | JOB_OBJECT_UILIMIT_WRITECLIPBOARD | JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS | JOB_OBJECT_UILIMIT_GLOBALATOMS | JOB_OBJECT_UILIMIT_DESKTOP | JOB_OBJECT_UILIMIT_EXITWINDOWS};
    if (!SetInformationJobObject(job, JobObjectExtendedLimitInformation, &li, sizeof li) || !SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui, sizeof ui)) {
        QALOG("SetInformationJobObject");
        goto fim;
    }

    SIZE_T tam = 0;
    InitializeProcThreadAttributeList(NULL, 4, 0, &tam);
    at = malloc(tam);
    if (!at || !InitializeProcThreadAttributeList(at, 4, 0, &tam)) {
        free(at);
        at = NULL;
        QALOG("InitializeProcThreadAttributeList");
        goto fim;
    }
    SECURITY_CAPABILITIES caps = {.AppContainerSid = sid};
    HANDLE herda[2] = {in_r, out_w};
    /* (Sem proibir código dinâmico: o desenho por software do Direct3D, que o leitor usa sem
     * placa, é compilado na hora.) */
    /* (Sem IMAGE_LOAD_NO_LOW_LABEL: o larpercord roda de uma cópia na pasta do
     * AppContainer, marcada como baixa integridade, e o CreateProcessW a recusaria com
     * erro 5.) */
    DWORD64 mit = PROCESS_CREATION_MITIGATION_POLICY_EXTENSION_POINT_DISABLE_ALWAYS_ON | PROCESS_CREATION_MITIGATION_POLICY_FONT_DISABLE_ALWAYS_ON |
        PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_REMOTE_ALWAYS_ON;
    DWORD sem_filhos = 1; /* PROCESS_CREATION_CHILD_PROCESS_RESTRICTED */
    if (!UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES, &caps, sizeof caps, NULL, NULL) ||
        !UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, herda, sizeof herda, NULL, NULL) ||
        !UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_MITIGATION_POLICY, &mit, sizeof mit, NULL, NULL) ||
        !UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_CHILD_PROCESS_POLICY, &sem_filhos, sizeof sem_filhos, NULL, NULL)) {
        QALOG("UpdateProcThreadAttribute");
        goto fim;
    }
    STARTUPINFOEXW si = {0};
    si.StartupInfo.cb = sizeof si;
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    si.StartupInfo.hStdInput = in_r;
    si.StartupInfo.hStdOutput = out_w;
    si.lpAttributeList = at;
    DWORD fl = CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT;
    BOOL abriu = CreateProcessW(copia, cmd, NULL, NULL, TRUE, fl, env, pasta_dir, &si.StartupInfo, &pi);
    if (!abriu) {
        QALOG("CreateProcessW");
        pi.hProcess = NULL;
        goto fim;
    }
    if (!AssignProcessToJobObject(job, pi.hProcess)) {
        QALOG("AssignProcessToJobObject");
        r = SEM_JAULA;
        goto fim;
    }
    if (!isolado(pi.hProcess)) {
        QALOG("isolado");
        r = SEM_JAULA;
        goto fim;
    }
    CloseHandle(in_r);
    CloseHandle(out_w);
    in_r = out_w = NULL;
    if (ResumeThread(pi.hThread) == (DWORD)-1) {
        QALOG("ResumeThread");
        goto fim;
    }

    struct escrita e = {in_w, pdf, n};
    th = CreateThread(NULL, 0, escreve, &e, 0, NULL);
    if (!th) {
        QALOG("CreateThread");
        goto fim;
    }
    in_w = NULL; /* Quem fecha é a thread. */
    ULONGLONG ate = GetTickCount64() + prazo_ms;
    static __thread uint8_t buf[65536];
    for (;;) {
        DWORD tem = 0, li2 = 0;
        if (parar(ud) || GetTickCount64() > ate) goto fim;
        if (!PeekNamedPipe(out_r, NULL, 0, NULL, &tem, NULL)) break; /* Ele fechou a saída. */
        if (tem == 0) {
            Sleep(2);
            continue;
        }
        if (!ReadFile(out_r, buf, tem > sizeof buf ? sizeof buf : tem, &li2, NULL)) break;
        if (!recebe(ud, buf, li2)) goto fim;
    }
    DWORD cod = NAO_ABRIU;
    if (WaitForSingleObject(pi.hProcess, 3000) == WAIT_OBJECT_0 && GetExitCodeProcess(pi.hProcess, &cod)) r = cod == 0 || cod == SEM_JAULA ? (int)cod : NAO_ABRIU;
fim:
    if (pi.hProcess) {
        /* Suspenso, parado ou acabado: daqui ele não passa, e a thread da entrada se solta. */
        TerminateProcess(pi.hProcess, NAO_ABRIU);
        WaitForSingleObject(pi.hProcess, 2000);
        CloseHandle(pi.hProcess);
        CloseHandle(pi.hThread);
    }
    if (job) CloseHandle(job);
    if (th) {
        WaitForSingleObject(th, INFINITE);
        CloseHandle(th);
    }
    if (in_r) CloseHandle(in_r);
    if (in_w) CloseHandle(in_w);
    if (out_r) CloseHandle(out_r);
    if (out_w) CloseHandle(out_w);
    if (at) {
        DeleteProcThreadAttributeList(at);
        free(at);
    }
    if (pasta_dir && cofree) cofree(pasta_dir);
    if (copiou) DeleteFileW(copia);
    FreeSid(sid);
    return r;
}
#endif
