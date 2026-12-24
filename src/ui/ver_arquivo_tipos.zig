//! O que o "Ver" sabe abrir, pelo nome do arquivo (ui/ver_arquivo.zig).
const std = @import("std");
const Lang = @import("../core/markdown.zig").Lang;

pub const Tipo = enum { texto, markdown, csv, xlsx, pdf };

const textos = [_][]const u8{
    "txt",  "log",  "json", "jsonc", "xml",  "html", "htm",  "css",  "scss", "js",   "mjs",  "cjs",  "jsx",    "ts",    "tsx",   "py",
    "rb",   "php",  "java", "kt",    "cs",   "c",    "h",    "cpp",  "hpp",  "cc",   "rs",   "go",   "zig",    "zon",   "lua",   "luau",
    "sh",   "bash", "zsh",  "fish",  "bat",  "cmd",  "ps1",  "sql",  "yml",  "yaml", "toml", "ini",  "cfg",    "conf",  "env",   "diff",
    "patch", "srt", "vtt",  "lrc",   "kdl",  "nix",  "swift", "dart", "r",   "tex",  "gradle", "properties", "svg", "reg", "desktop", "service",
};

pub fn ext(nome: []const u8) []const u8 {
    const p = std.mem.lastIndexOfScalar(u8, nome, '.') orelse return "";
    return nome[p + 1 ..];
}

pub fn tipoDe(nome: []const u8) ?Tipo {
    var b: [12]u8 = undefined;
    const e0 = ext(nome);
    if (e0.len == 0 or e0.len > b.len) return null;
    const e = std.ascii.lowerString(&b, e0);
    if (std.mem.eql(u8, e, "pdf")) return .pdf;
    if (std.mem.eql(u8, e, "md") or std.mem.eql(u8, e, "markdown")) return .markdown;
    if (std.mem.eql(u8, e, "csv") or std.mem.eql(u8, e, "tsv")) return .csv;
    if (std.mem.eql(u8, e, "xlsx") or std.mem.eql(u8, e, "xlsm")) return .xlsx;
    for (textos) |t| if (std.mem.eql(u8, t, e)) return .texto;
    return null;
}

pub fn lingua(nome: []const u8) Lang {
    return Lang.fromTag(ext(nome));
}

/// Onde `q` (já em minúsculas) aparece em `s`, sem diferenciar maiúsculas (só ASCII).
pub fn acha(s: []const u8, q: []const u8) ?usize {
    return if (q.len == 0) null else std.ascii.findIgnoreCase(s, q);
}

test "ver: o tipo pelo nome" {
    try std.testing.expectEqual(Tipo.pdf, tipoDe("Conta.PDF").?);
    try std.testing.expectEqual(Tipo.markdown, tipoDe("README.md").?);
    try std.testing.expectEqual(Tipo.xlsx, tipoDe("a.b.xlsx").?);
    try std.testing.expectEqual(Tipo.texto, tipoDe("message.txt").?);
    for ([_][]const u8{ "foto.png", "sem", "x.", "a.exe", "nome.pdf.exe" }) |n| try std.testing.expect(tipoDe(n) == null);
}
