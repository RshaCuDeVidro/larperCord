//! QA da compressão de anexos (ui/comprimir.zig), com arquivos grandes de verdade
//! (tools/qa_comprimir_arquivos.sh): a foto acima do limite abre a janela, a prévia sai, o
//! formato e a qualidade mudam o resultado e o comprimido entra na bandeja cabendo; o vídeo
//! comprime por trás e espera a pessoa voltar à conversa; cancelar e tirar apagam o que era
//! temporário; vários de uma vez; o botão da bandeja; sozinho; os limites do Nitro e do
//! servidor. Os que saem ficam em qa-out/comprimido para o ffprobe
//! (tools/qa_comprimir_confere.sh). `comprimir-tema`: a janela em outro tema e estreita;
//! `comprimir-sem-ffmpeg`: a janela explica (com LARPER_NO_FFMPEG).
const std = @import("std");
const c = @import("c");
const App = @import("app.zig").App;
const R = @import("qa_runner.zig");
const Op = R.Op;
const qa = @import("ui/qa.zig");
const gw = @import("net/fake_gateway.zig");
const types = @import("core/types.zig");
const comprimir = @import("ui/comprimir.zig");
const app_comprimir = @import("app_comprimir.zig");
const temporarios = @import("platform/temporarios.zig");

const MiB = 1024 * 1024;

fn s(name: []const u8) Op {
    return .{ .section = name };
}
fn click(k: []const u8) Op {
    return .{ .click = .{ .mark = k } };
}
fn expect(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 5000 } };
}
fn demora(name: []const u8, f: *const fn (*App) bool) Op {
    return .{ .expect = .{ .name = name, .check = f, .timeout_ms = 240_000 } };
}
fn run(f: *const fn (*App) void) Op {
    return .{ .run = f };
}
fn em(k: []const u8, fx: f32) Op {
    return .{ .click = .{ .at = .{ .key = k, .fx = fx, .fy = 0.5 } } };
}

fn anexar(comptime nome: []const u8) Op {
    return run(struct {
        fn f(app: *App) void {
            var buf: [1024]u8 = undefined;
            const cwd = c.SDL_GetCurrentDirectory() orelse return;
            defer c.SDL_free(cwd);
            app.attachFile(std.fmt.bufPrint(&buf, "{s}qa-out/comprimir/{s}", .{ std.mem.span(cwd), nome }) catch return);
        }
    }.f);
}

/// Guarda o que está na bandeja para o ffprobe de fora.
fn guardar(comptime prefixo: []const u8) Op {
    return run(struct {
        fn f(app: *App) void {
            _ = c.SDL_CreateDirectory("qa-out/comprimido");
            for (app.st.uploads.items, 0..) |u, i| {
                var b: [600]u8 = undefined;
                const z = std.fmt.bufPrintSentinel(&b, "qa-out/comprimido/" ++ prefixo ++ "-{d}-{s}", .{ i, u.name() }, 0) catch continue;
                _ = c.SDL_CopyFile(u.path.ptr, z.ptr);
            }
        }
    }.f);
}

fn esvaziar(app: *App) void {
    while (app.st.uploads.items.len > 0) app.handle(.{ .remove_upload = 0 });
}

/// Quantos arquivos nossos há na pasta temporária.
fn temporariosAgora() usize {
    var b: [1100]u8 = undefined;
    const p = temporarios.novo(&b, "x") orelse return 0;
    // <pasta>/<n>/x: a subpasta da sondagem sai logo.
    var pb: [1100]u8 = undefined;
    const pasta = std.fmt.bufPrintSentinel(&pb, "{s}", .{std.fs.path.dirname(std.fs.path.dirname(p).?).?}, 0) catch return 0;
    temporarios.apagar(p);
    var n: c_int = 0;
    const l = c.SDL_GlobDirectory(pasta.ptr, null, 0, &n);
    if (l == null) return 0;
    c.SDL_free(@ptrCast(l));
    return @intCast(n);
}
/// O que foi "enviado": quem apaga depois do envio é a rede de verdade (net/discord.zig), não
/// a de mentira.
var enviados: usize = 0;
fn semTemporarios(_: *App) bool {
    return comprimir.vazio() and temporariosAgora() == enviados;
}
fn contarEnviados(_: *App) void {
    enviados = temporariosAgora();
}
fn umSo(_: *App) bool {
    // A subpasta e o arquivo.
    return enviados == 2;
}

fn sem(_: *App) bool {
    return comprimir.vazio();
}
fn aberta(app: *App) bool {
    return app.st.popup == .comprimir and qa.find("comprimir-painel") != null;
}
fn fechada(app: *App) bool {
    return app.st.popup == .none;
}
fn previaPronta(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return v.previa and v.atual and v.size <= v.alvo and v.alvo < v.limite and v.limite == 20 * MiB;
}
fn dePe(_: *App) bool {
    // 6000×4000 com a orientação 6: sai de pé.
    const v = comprimir.visto(0) orelse return false;
    return v.h > v.w and v.w > 1000;
}
fn terminaEm(app: *App, i: usize, fim: []const u8) bool {
    const ups = app.st.uploads.items;
    return ups.len > i and std.mem.endsWith(u8, ups[i].path, fim) and ups[i].size <= 20 * MiB and types.isPrivateFile(ups[i].path);
}
fn fotoWebp(app: *App) bool {
    return terminaEm(app, 0, "/Foto da praia.webp") and app.st.uploads.items[0].height > app.st.uploads.items[0].width and app.st.popup == .none;
}
fn fotoJpg(app: *App) bool {
    return terminaEm(app, 0, "/Foto da praia.jpg") and app.st.uploads.items.len == 1;
}
fn quadroVideo(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return v.previa and v.dur_ms > 19_000 and v.dur_ms < 21_000 and qa.find("comprimir:som:1") != null and qa.find("comprimir:ini") != null;
}
fn fazendo(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return std.mem.eql(u8, v.fase, "fazendo");
}
fn cartao(app: *App) bool {
    return app.st.popup == .none and qa.find("comprimir-cartao:0") != null;
}
var canal_antes: types.Id = 0;
fn outroCanal(app: *App) void {
    canal_antes = app.st.activeChannel() orelse 0;
    var it = app.store.channels.iterator();
    while (it.next()) |e| {
        const cs = e.value_ptr.*;
        if (cs.info.id != canal_antes and cs.info.guild == 0) return app.openChannel(cs.info.id, false);
    }
}
fn voltar(app: *App) void {
    app.openChannel(canal_antes, false);
}
fn noOutro(app: *App) bool {
    return app.st.activeChannel() != canal_antes and app.st.uploads.items.len == 0;
}
fn esperaLa(app: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return std.mem.eql(u8, v.fase, "feito") and app.st.uploads.items.len == 0 and app.st.activeChannel() != canal_antes;
}
fn videoEntrou(app: *App) bool {
    return terminaEm(app, 0, "/-clipe grande.mp4") and app.st.uploads.items[0].size > 14 * MiB;
}
fn enviado(app: *App) bool {
    const f = gw.sent.send_file[0..gw.sent.send_file_len.load(.acquire)];
    return app.st.uploads.items.len == 0 and std.mem.endsWith(u8, f, "/-clipe grande.mp4") and types.isPrivateFile(f);
}
fn segurou(app: *App) bool {
    return std.mem.startsWith(u8, std.mem.sliceTo(&app.st.input, 0), "legenda") and !comprimir.vazio();
}
fn naoCabe(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return v.alvo < 200 * 1024;
}
fn cortou(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return v.previa;
}
fn tres(app: *App) bool {
    const ups = app.st.uploads.items;
    return ups.len == 3 and terminaEm(app, 0, "/Foto da praia.jpg") and terminaEm(app, 1, "/vazada.webp") and terminaEm(app, 2, "/anima.gif");
}
fn tresMedidos(_: *App) bool {
    for (0..3) |i| {
        const v = comprimir.visto(i) orelse return false;
        if (std.mem.eql(u8, v.fase, "olhando")) return false;
    }
    return qa.find("comprimir:arquivo:2") != null;
}
fn quebrado(_: *App) bool {
    const v = comprimir.visto(0) orelse return false;
    return v.falha == .nao_abriu and qa.find("comprimir:falha:nao_abriu") != null;
}
fn recusou(app: *App) bool {
    return app.st.popup == .none and app.st.uploads.items.len == 0 and std.mem.indexOf(u8, app.st.toast.text(), "20.0 MB") != null;
}
fn curtoNaBandeja(app: *App) bool {
    return app.st.uploads.items.len == 1 and qa.find("upload-comprimir:0") != null;
}
var curto_antes: u64 = 0;
fn marcarSpoiler(app: *App) void {
    app.st.uploads.items[0].spoiler = true;
    curto_antes = app.st.uploads.items[0].size;
}
fn curtoMenor(app: *App) bool {
    return app.st.uploads.items.len == 1 and terminaEm(app, 0, "/curto.mp4") and app.st.uploads.items[0].spoiler and app.st.uploads.items[0].size < curto_antes;
}
fn sozinhoOn(app: *App) void {
    app.st.settings.comprimir_sozinho = true;
}
fn desligar(app: *App) void {
    app.st.settings.comprimir_anexos = false;
}
fn religar(app: *App) void {
    app.st.settings.comprimir_anexos = true;
    app.st.settings.comprimir_sozinho = false;
}
fn nitro(app: *App) void {
    app.store.premium_type = 2;
}
fn semNitro(app: *App) void {
    app.store.premium_type = 0;
}
fn grandePassou(app: *App) bool {
    return app.st.uploads.items.len == 1 and app.st.uploads.items[0].size > 20 * MiB and app.st.popup == .none and app.st.limite_anexo == 500 * MiB;
}
fn abriuNoEnvio(app: *App) bool {
    return aberta(app) and app.st.uploads.items.len == 1 and app.st.input[0] != 0;
}
fn servidores(app: *App) bool {
    // Cada servidor da demonstração tem um nível: o limite acompanha.
    const esperado = [_]u64{ 20, 20, 50, 100 };
    var vistos: u32 = 0;
    var it = app.store.channels.iterator();
    while (it.next()) |e| {
        const cs = e.value_ptr.*;
        const g = app.store.guild(cs.info.guild) orelse continue;
        if (app_comprimir.limite(app, cs.info.id) != esperado[@min(g.boost_tier, 3)] * MiB) return false;
        vistos |= @as(u32, 1) << @intCast(@min(g.boost_tier, 3));
    }
    return @popCount(vistos) >= 3;
}

pub const ops = [_]Op{
    s("Comprimir: o limite de cada lugar"),
    run(semNitro),
    expect("o limite segue o nível do servidor", servidores),

    s("Comprimir: uma foto acima do limite"),
    anexar("Foto da praia.jpg"),
    expect("a janela abre", aberta),
    demora("a prévia fica pronta e cabe no alvo", previaPronta),
    expect("a foto deitada pelo Exif está de pé", dePe),
    .{ .shot = "comprimir-01-foto" },
    click("comprimir:formato:2"),
    .{ .wait = 700 },
    demora("em WebP também cabe", previaPronta),
    .{ .shot = "comprimir-02-webp" },
    click("comprimir:ok"),
    demora("entra na bandeja como .webp, com o mesmo nome", fotoWebp),
    .{ .shot = "comprimir-03-bandeja" },
    guardar("foto"),
    run(esvaziar),
    expect("tirar da bandeja apaga o temporário", semTemporarios),

    s("Comprimir: fechar a janela larga tudo"),
    anexar("Foto da praia.jpg"),
    expect("abre", aberta),
    demora("prévia", previaPronta),
    .{ .key = .{ .key = c.ImGuiKey_Escape } },
    expect("Esc fecha", fechada),
    demora("nada fica na pasta temporária", semTemporarios),

    s("Comprimir: o vídeo, por trás e trocando de conversa"),
    anexar("-clipe grande.mp4"),
    expect("abre", aberta),
    demora("o quadro e a duração aparecem", quadroVideo),
    .{ .shot = "comprimir-04-video" },
    em("comprimir:alvo", 0.03),
    expect("um tamanho pequeno demais", naoCabe),
    .{ .wait = 300 },
    .{ .shot = "comprimir-05-nao-cabe" },
    click("comprimir:padrao"),
    click("comprimir:ok"),
    demora("começa", fazendo),
    .{ .wait = 1500 },
    .{ .shot = "comprimir-06-andamento" },
    click("comprimir:fundo"),
    expect("fechar deixa o cartão com o andamento", cartao),
    .{ .shot = "comprimir-07-cartao" },
    click("composer-box"),
    .{ .text = "legenda" },
    .{ .key = .{ .key = c.ImGuiKey_Enter } },
    .{ .wait = 400 },
    expect("mandar espera o arquivo (o texto fica)", segurou),
    run(outroCanal),
    expect("na outra conversa a bandeja está vazia", noOutro),
    demora("fica pronto e espera, sem entrar aqui", esperaLa),
    .{ .shot = "comprimir-08-outra" },
    run(voltar),
    expect("de volta, entra na bandeja", videoEntrou),
    guardar("video"),
    click("composer-box"),
    .{ .key = .{ .key = c.ImGuiKey_Enter } },
    demora("o comprimido é o que vai", enviado),
    run(contarEnviados),
    expect("e só ele sobrou", umSo),

    s("Comprimir: cancelar o vídeo"),
    anexar("-clipe grande.mp4"),
    demora("mede", quadroVideo),
    click("comprimir:som:1"),
    click("comprimir:lado:2"),
    em("comprimir:ini", 0.5),
    .{ .wait = 900 },
    demora("a prévia segue o corte", cortou),
    .{ .shot = "comprimir-09-corte" },
    click("comprimir:ok"),
    demora("começa", fazendo),
    .{ .wait = 800 },
    click("comprimir:fundo"),
    expect("cartão", cartao),
    click("comprimir-cartao-x:0"),
    demora("o × cancela e apaga tudo", semTemporarios),
    anexar("-clipe grande.mp4"),
    demora("mede de novo", quadroVideo),
    click("comprimir:som:1"),
    click("comprimir:lado:2"),
    em("comprimir:ini", 0.5),
    click("comprimir:ok"),
    demora("o cortado, sem som, entra", struct {
        fn f(app: *App) bool {
            return terminaEm(app, 0, "/-clipe grande.mp4");
        }
    }.f),
    guardar("cortado"),
    run(esvaziar),
    demora("limpo", semTemporarios),

    s("Comprimir: vários de uma vez"),
    anexar("Foto da praia.jpg"),
    anexar("vazada.png"),
    anexar("anima.gif"),
    demora("os três medidos", tresMedidos),
    .{ .wait = 600 },
    demora("prévia do primeiro", previaPronta),
    .{ .shot = "comprimir-10-tres" },
    click("comprimir:arquivo:1"),
    .{ .wait = 6000 },
    .{ .shot = "comprimir-11-vazada" },
    click("comprimir:arquivo:2"),
    .{ .wait = 1500 },
    .{ .shot = "comprimir-12-gif" },
    click("comprimir:ok"),
    demora("os três entram, na ordem", tres),
    .{ .shot = "comprimir-13-tres-bandeja" },
    guardar("tres"),
    run(esvaziar),
    demora("limpo", semTemporarios),

    s("Comprimir: o que não dá"),
    anexar("quebrado.mp4"),
    demora("um vídeo quebrado diz que não abriu", quebrado),
    .{ .shot = "comprimir-14-quebrado" },
    click("comprimir:cancelar"),
    expect("fecha", fechada),
    anexar("dados.bin"),
    expect("outro tipo é recusado com o limite daqui", recusou),
    run(desligar),
    anexar("Foto da praia.jpg"),
    expect("desligado em Recursos, só recusa", recusou),
    run(religar),

    s("Comprimir: o botão da bandeja"),
    anexar("curto.mp4"),
    expect("cabe: entra direto, com o botão", curtoNaBandeja),
    run(marcarSpoiler),
    click("upload-comprimir:0"),
    expect("abre a janela", aberta),
    .{ .wait = 1200 },
    click("comprimir:ok"),
    demora("o menor entra no lugar, ainda como spoiler", curtoMenor),
    guardar("curto"),
    run(esvaziar),
    demora("limpo", semTemporarios),

    s("Comprimir: sem perguntar"),
    run(sozinhoOn),
    anexar("Foto da praia.jpg"),
    expect("a janela não abre, o cartão aparece", cartao),
    demora("entra sozinho na bandeja", fotoJpg),
    run(esvaziar),
    run(religar),

    s("Comprimir: com o Nitro e depois sem"),
    run(nitro),
    .{ .wait = 100 },
    anexar("Foto da praia.jpg"),
    expect("500 MB: entra como está", grandePassou),
    run(semNitro),
    click("composer-box"),
    .{ .text = "oi" },
    .{ .key = .{ .key = c.ImGuiKey_Enter } },
    expect("mandar onde não cabe abre a janela, sem perder o texto", abriuNoEnvio),
    click("comprimir:cancelar"),
    run(esvaziar),
    demora("limpo", semTemporarios),
};

/// Outro tema, idioma e uma janela estreita.
pub const ops_tema = [_]Op{
    s("Comprimir: a janela em outro tema"),
    run(semNitro),
    anexar("Foto da praia.jpg"),
    anexar("vazada.png"),
    demora("prévia", previaPronta),
    .{ .shot = "comprimir-tema-01" },
    click("comprimir:arquivo:1"),
    .{ .wait = 6000 },
    click("comprimir:formato:1"),
    .{ .wait = 6000 },
    .{ .shot = "comprimir-tema-02-vazada-jpeg" },
    .{ .resize = .{ 460, 720 } },
    .{ .wait = 500 },
    .{ .shot = "comprimir-tema-03-estreita" },
    click("comprimir:cancelar"),
    demora("limpo", sem),
    anexar("-clipe grande.mp4"),
    .{ .wait = 2500 },
    .{ .shot = "comprimir-tema-04-video-estreita" },
    .{ .resize = .{ 1280, 800 } },
    .{ .wait = 500 },
    .{ .shot = "comprimir-tema-05-video" },
    click("comprimir:cancelar"),
    demora("limpo", sem),
    anexar("curto.mp4"),
    .{ .wait = 400 },
    .{ .shot = "comprimir-tema-06-bandeja" },
    run(esvaziar),
    run(struct {
        fn f(app: *App) void {
            app.st.settings.page = .recursos;
            app.handle(.open_settings);
        }
    }.f),
    .{ .wait = 400 },
    click("features-search"),
    .{ .text = "compress" },
    .{ .wait = 300 },
    expect("o cartão em Recursos, com a opção de não perguntar", struct {
        fn f(_: *App) bool {
            return qa.find("feature-card:comprimir") != null;
        }
    }.f),
    .{ .shot = "comprimir-tema-07-recursos" },
};

fn semFfmpeg(_: *App) bool {
    return qa.find("comprimir:falha:sem_ffmpeg") != null and qa.find("comprimir:de-novo") != null;
}
pub const ops_sem = [_]Op{
    s("Comprimir: sem o programa FFmpeg"),
    run(semNitro),
    anexar("-clipe grande.mp4"),
    expect("a janela explica", semFfmpeg),
    .{ .shot = "comprimir-sem-ffmpeg" },
    click("comprimir:de-novo"),
    .{ .wait = 500 },
    expect("continua explicando", semFfmpeg),
    click("comprimir:cancelar"),
    anexar("Foto da praia.jpg"),
    demora("a imagem não precisa dele", previaPronta),
    click("comprimir:cancelar"),
    demora("limpo", semTemporarios),
};
