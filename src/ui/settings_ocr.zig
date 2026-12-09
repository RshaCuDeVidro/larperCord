//! Configurações → Privacidade → Texto dentro das imagens: a opção, se o Tesseract foi
//! achado (a versão, os idiomas instalados e os que a leitura usa), como instalar quando
//! não foi, e "Ler as imagens desta conversa". Quem faz o trabalho é app_ocr.zig.
const std = @import("std");
const anim = @import("anim.zig");
const i18n = @import("i18n.zig");
const sys = @import("../platform/sys.zig");
const ocr = @import("../core/ocr.zig");
const tess = @import("../platform/tesseract.zig");
const ocr_imagens = @import("../net/ocr_imagens.zig");
const app_ocr = @import("../app_ocr.zig");
const openUrl = @import("attachments.zig").openUrl;

const windows_url = "https://github.com/UB-Mannheim/tesseract/wiki";

/// `p` é a página das configurações (settings.zig).
pub fn section(p: anytype) void {
    const ctx = p.ctx;
    const s = &ctx.st.settings;
    p.heading(i18n.tr("Texto dentro das imagens", "Text inside images"));
    // A página aberta procura o Tesseract (uma vez, numa thread); a busca das Configurações
    // lendo a página fora da tela (ui/coleta.zig) não conta como aberta.
    if (!tess.probed() and !@import("coleta.zig").ativa) ocr_imagens.requestProbe(0);
    const st = tess.current();
    const ok = tess.probed() and st.usable();
    // Sem o Tesseract, a opção não liga (desligar sempre pode).
    p.toggleIf(i18n.tr("Achar texto dentro das imagens", "Find text inside images"), i18n.tr("As imagens que a conversa já baixou são lidas pelo Tesseract deste computador, com o app parado e fora de call, uma de cada vez e devagar, e o texto entra na busca local: \"erro 500\" acha o print. Nada é baixado de novo para isso, e o texto fica no cache desta conta, apagado junto com ele. Spoilers e conteúdo sensível ficam de fora.", "Images the chat already downloaded are read by this computer's Tesseract, while the app is idle and outside calls, one at a time and slowly, and the text goes into local search: \"error 500\" finds the screenshot. Nothing is downloaded again for this, and the text stays in this account's cache, cleared along with it. Spoilers and sensitive content are left out."), &s.ocr_images, ok or s.ocr_images);
    var buf: [400]u8 = undefined;
    if (!tess.probed()) {
        p.note(i18n.tr("Procurando o Tesseract…", "Looking for Tesseract…"));
        anim.every(250);
        return;
    }
    if (st.disabled) {
        p.note(i18n.tr("LARPER_NO_TESSERACT está definido: o Tesseract não é carregado.", "LARPER_NO_TESSERACT is set: Tesseract isn't loaded."));
        return;
    }
    const code = ocr.tessCode(i18n.current()) orelse "eng";
    if (!st.found) {
        p.note(i18n.tr("O Tesseract não está instalado (ou não foi achado), então esta opção fica desligada. Ele é livre e roda só neste computador: instale e clique em Procurar de novo.", "Tesseract isn't installed (or wasn't found), so this option stays off. It's free and runs only on this computer: install it and click Search again."));
        if (st.failed().len > 0) p.note(i18n.fmt(&buf, "Achei {s}, mas ela não abriu (outra arquitetura ou versão antiga demais).", "Found {s}, but it didn't load (another architecture or a version that's too old).", .{st.failed()}));
        installHelp(p, code);
    } else if (st.n_langs == 0) {
        p.note(i18n.fmt(&buf, "Tesseract {s} achado, mas nenhum idioma (.traineddata). Instale pelo menos um:", "Tesseract {s} found, but no language (.traineddata). Install at least one:", .{st.version()}));
        installHelp(p, code);
    } else {
        var lb: [400]u8 = undefined;
        var n: usize = 0;
        for (0..st.n_langs) |i| {
            const sep: []const u8 = if (i > 0) ", " else "";
            const piece = std.fmt.bufPrint(lb[n..], "{s}{s}", .{ sep, st.lang(i) }) catch break;
            n += piece.len;
        }
        var list: [tess.max_langs][]const u8 = undefined;
        var pb: [64]u8 = undefined;
        const using = ocr.pickLangs(&pb, st.langList(&list), i18n.current());
        p.note(i18n.fmt(&buf, "Tesseract {s} · idiomas instalados: {s} · lendo com: {s}", "Tesseract {s} · installed languages: {s} · reading with: {s}", .{ st.version(), lb[0..n], using }));
        if (!std.mem.startsWith(u8, using, code) and !std.mem.eql(u8, code, "eng")) {
            p.note(i18n.fmt(&buf, "O idioma da interface ({s}) não está instalado; o texto em outras línguas pode sair errado.", "The interface language ({s}) isn't installed; text in other languages may come out wrong.", .{code}));
        }
        const read = ocr_imagens.read_count.load(.monotonic);
        if (read > 0) p.note(i18n.fmt(&buf, "Lidas nesta sessão: {d} imagens.", "Read this session: {d} images.", .{read}));
        if (ctx.st.activeChannel()) |ch| {
            if (p.buttonSoft(i18n.tr("Ler as imagens desta conversa", "Read this conversation's images"))) {
                const r = app_ocr.indexChannel(ctx.store, ch);
                switch (r.ask) {
                    .ok => ctx.st.showToast(ctx.now_ms, false, "lendo {d} imagens, uma de cada vez", "reading {d} images, one at a time", .{r.count}),
                    .none => ctx.st.showToast(ctx.now_ms, false, "nenhuma imagem nova para ler nas mensagens carregadas", "no new images to read in the loaded messages", .{}),
                    .no_tesseract, .not_probed => ctx.st.showToast(ctx.now_ms, true, "o Tesseract não está pronto", "Tesseract isn't ready", .{}),
                }
            }
            p.note(i18n.tr("Baixa de novo as imagens das mensagens carregadas da conversa aberta, num tamanho bom para ler, mesmo com a opção desligada. Pausa numa call.", "Downloads again the images of the loaded messages in the open conversation, at a size good for reading, even with the option off. Pauses during a call."));
        }
        return;
    }
    if (p.buttonSoft(i18n.tr("Procurar de novo", "Search again"))) ocr_imagens.reprobe(0);
}

fn installHelp(p: anytype, code: []const u8) void {
    var buf: [200]u8 = undefined;
    if (sys.windows) {
        p.note(i18n.tr("No Windows: o instalador da UB Mannheim (marque os idiomas que quer na instalação). O app procura em C:\\Program Files\\Tesseract-OCR e no PATH.", "On Windows: the UB Mannheim installer (tick the languages you want during setup). The app looks in C:\\Program Files\\Tesseract-OCR and on the PATH."));
        if (p.buttonSoft(i18n.tr("Abrir a página do instalador", "Open the installer page"))) openUrl(windows_url);
        return;
    }
    p.line(.medium, 14, p.ctx.col(.muted), std.fmt.bufPrint(&buf, "Arch: sudo pacman -S tesseract tesseract-data-{s}", .{code}) catch "", 24);
    p.line(.medium, 14, p.ctx.col(.muted), std.fmt.bufPrint(&buf, "Debian, Ubuntu: sudo apt install tesseract-ocr tesseract-ocr-{s}", .{code}) catch "", 24);
    p.line(.medium, 14, p.ctx.col(.muted), std.fmt.bufPrint(&buf, "Fedora: sudo dnf install tesseract tesseract-langpack-{s}", .{code}) catch "", 24);
    p.y += 6;
}
