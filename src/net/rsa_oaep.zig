//! A chave RSA da entrada pelo celular (net/remote_auth.zig): 2048 bits, feita a cada
//! tentativa e jogada fora no fim, com a parte pública em SPKI/DER (o que vai no `init`)
//! e a decifragem RSA-OAEP com SHA-256 no hash e no MGF1, sem rótulo (o RSA-OAEP do
//! WebCrypto, que é o que o Discord usa). Pelo libcrypto do OpenSSL 3 que o app já liga
//! (o sistema no Linux, o de .deps no Windows): as funções são declaradas aqui, sem os
//! cabeçalhos dele.
const std = @import("std");

const EVP_PKEY = opaque {};
const EVP_PKEY_CTX = opaque {};
const EVP_MD = opaque {};

extern fn EVP_PKEY_CTX_new_id(id: c_int, e: ?*anyopaque) ?*EVP_PKEY_CTX;
extern fn EVP_PKEY_CTX_new(pkey: *EVP_PKEY, e: ?*anyopaque) ?*EVP_PKEY_CTX;
extern fn EVP_PKEY_CTX_free(ctx: *EVP_PKEY_CTX) void;
extern fn EVP_PKEY_keygen_init(ctx: *EVP_PKEY_CTX) c_int;
extern fn EVP_PKEY_CTX_set_rsa_keygen_bits(ctx: *EVP_PKEY_CTX, bits: c_int) c_int;
extern fn EVP_PKEY_keygen(ctx: *EVP_PKEY_CTX, out: *?*EVP_PKEY) c_int;
extern fn EVP_PKEY_free(pkey: *EVP_PKEY) void;
extern fn i2d_PUBKEY(pkey: *EVP_PKEY, out: ?*?[*]u8) c_int;
extern fn EVP_PKEY_decrypt_init(ctx: *EVP_PKEY_CTX) c_int;
extern fn EVP_PKEY_decrypt(ctx: *EVP_PKEY_CTX, out: ?[*]u8, outlen: *usize, in: [*]const u8, inlen: usize) c_int;
extern fn EVP_PKEY_CTX_set_rsa_padding(ctx: *EVP_PKEY_CTX, pad: c_int) c_int;
extern fn EVP_PKEY_CTX_set_rsa_oaep_md(ctx: *EVP_PKEY_CTX, md: *const EVP_MD) c_int;
extern fn EVP_PKEY_CTX_set_rsa_mgf1_md(ctx: *EVP_PKEY_CTX, md: *const EVP_MD) c_int;
extern fn EVP_sha256() *const EVP_MD;

const evp_pkey_rsa = 6;
const rsa_pkcs1_oaep_padding = 4;

pub const bits = 2048;
/// O bloco cifrado tem o tamanho do módulo.
pub const block = bits / 8;

pub const Key = struct {
    pkey: *EVP_PKEY,

    /// Uma chave nova. Leva alguns décimos de segundo: fora da thread da interface.
    pub fn generate() ?Key {
        const ctx = EVP_PKEY_CTX_new_id(evp_pkey_rsa, null) orelse return null;
        defer EVP_PKEY_CTX_free(ctx);
        if (EVP_PKEY_keygen_init(ctx) <= 0) return null;
        if (EVP_PKEY_CTX_set_rsa_keygen_bits(ctx, bits) <= 0) return null;
        var out: ?*EVP_PKEY = null;
        if (EVP_PKEY_keygen(ctx, &out) <= 0) return null;
        return .{ .pkey = out orelse return null };
    }

    pub fn deinit(k: Key) void {
        EVP_PKEY_free(k.pkey);
    }

    /// A parte pública em SPKI/DER (o `exportKey("spki")` do WebCrypto).
    pub fn spki(k: Key, out: []u8) ?[]u8 {
        const n = i2d_PUBKEY(k.pkey, null);
        if (n <= 0 or @as(usize, @intCast(n)) > out.len) return null;
        var p: ?[*]u8 = out.ptr;
        if (i2d_PUBKEY(k.pkey, &p) != n) return null;
        return out[0..@intCast(n)];
    }

    /// Decifra um bloco RSA-OAEP (SHA-256, MGF1-SHA-256, sem rótulo). null = não é um
    /// bloco desta chave (ou o enchimento não confere).
    pub fn decrypt(k: Key, cipher: []const u8, out: []u8) ?[]u8 {
        if (cipher.len != block or out.len < block) return null;
        const ctx = EVP_PKEY_CTX_new(k.pkey, null) orelse return null;
        defer EVP_PKEY_CTX_free(ctx);
        if (EVP_PKEY_decrypt_init(ctx) <= 0) return null;
        if (!oaep(ctx)) return null;
        var n: usize = out.len;
        if (EVP_PKEY_decrypt(ctx, out.ptr, &n, cipher.ptr, cipher.len) <= 0) return null;
        return out[0..n];
    }
};

fn oaep(ctx: *EVP_PKEY_CTX) bool {
    return EVP_PKEY_CTX_set_rsa_padding(ctx, rsa_pkcs1_oaep_padding) > 0 and
        EVP_PKEY_CTX_set_rsa_oaep_md(ctx, EVP_sha256()) > 0 and
        EVP_PKEY_CTX_set_rsa_mgf1_md(ctx, EVP_sha256()) > 0;
}

// --- Testes (só onde o teste liga o OpenSSL: build.zig, `tls_test`) -------------------

extern fn EVP_PKEY_encrypt_init(ctx: *EVP_PKEY_CTX) c_int;
extern fn EVP_PKEY_encrypt(ctx: *EVP_PKEY_CTX, out: ?[*]u8, outlen: *usize, in: [*]const u8, inlen: usize) c_int;
extern fn d2i_AutoPrivateKey(a: ?*?*EVP_PKEY, pp: *?[*]const u8, length: c_long) ?*EVP_PKEY;
extern fn d2i_PUBKEY(a: ?*?*EVP_PKEY, pp: *?[*]const u8, length: c_long) ?*EVP_PKEY;

/// A chave privada de teste (DER, base64): RSA-2048 descartável, feita só para este
/// teste (`openssl genpkey`); a pública dela está em net/remote_auth_proto.zig.
const test_key_b64 =
    "MIIEpAIBAAKCAQEAveFMPBlMMp6cenRd5czyo2rPpZC6Adbr2DgT+RexXnK+qB+hygsskO/vt4WW9/JPsnhCtSBk64rGYgKp" ++
    "5qGdP6B53orKpRY9fLgWyz5pVQuHricRJOPF7Jl5bYo82+CD8/Sn4/leTwYdd4U12yjUsWIct1g1AdDbkI2uMYugoYcLi6UP" ++
    "PS67ki8REQU9q6XuidNw46WIrixjAZ2+DumWq6VUnZTEWT/YtOGNyj7MNkToL7ABiBnH/Y/l+89dKJ46GUnEc/66xZyEl6CZ" ++
    "HGAAaTbd0+gIz/NJOJy3ginFRFa+6opFlxgh6NKr4T8V6IGkvzTHQfWH2Pjzg7b5ttksowIDAQABAoIBABxezUUtgnUNvdOO" ++
    "D3mGZbqE+wGB3kjoE9T6jAFryNST0GjOUR4fDUmaj/abvzLMwZuo3E6zyGBpG7sJKtmKzDP1hj/5/M0txYIc/0reyF4smtkq" ++
    "fSVF4wy24a28OdugcBbDN1KYr76e60gwXxufvifCwQej5kefLS8r/BrrAdUgVmLJPD58rVJq+N8gA50YeFczfyOWXuXjyiyI" ++
    "JPVtcViNhkkBAMSzHDLc01l9II2JEJeXeecErUikL9FIejh93WnRyFBPDNNWTkPOpt3peB8koqDI486u55buIWI19nexoBUa" ++
    "ozoR8ErpqebOwyEOWl+EeKfvoodZ8+caxNcCVAECgYEA54Q1yCo4njL8fIb9h8vCvRQkbuCQ1ZZr9GjwVzykfLgxMd0/+07w" ++
    "Y75ce29YeG60iMAj7HXJdd0Yape6JqORBQiUCnTRDFswcKl3hTHh6ueP/K9Q+EOHAhuwp/nw62NgV7t8WQipdrt5FjThrugk" ++
    "NZoTedZ9V+EzjxYYp52vQQsCgYEA0fXgPoGT7HRQZxlGYko8/FgX1ee/TSAMJIx8a+eKXLjrzNQ4FdvHEUBStpUH8nR9Lg8g" ++
    "ijwuU3OrjGX1HxHOueJMrWSiCzdOwUK84I4KDpam1Unvn9PhqAGVQU0Ms9/qEayuwIMAzY9j6pN1Z2yqhV7iww5j1dm+0tT5" ++
    "Mq3kMckCgYAW/mWNDMx0weGbyJhznUQpHVAFBx67Z+Yu7yE3uNkpXe3c4vmQzyVG8sgipktmIrChiFvJB2XL4/qh05H0dnhX" ++
    "xKNXaoS8sm3cMqihPPQQLZF6ajsjfSlyhyeDd2p7JnKSJBfUi+yw0yvSjcwAYCQAgt3+UtQ+HyrMwkgOlbWrQwKBgQClkfCZ" ++
    "OhPNllfFRbA0WHjJQirhuxQnnMsWk1aWvQtmXUlNyFjGG/9agk/3vYR71RLWHIW7nQOnOYMhf1GSg7dy7Jss7Tu//ohzbM6H" ++
    "gls57+F2NwzpC+xaUY1C5qDKxBvQfk18cJJUh+vyEwC1Y4MBE7dcvF9MR57soZg2N9zIyQKBgQDIrdj3UN/WxUH22BnnyOr4" ++
    "YfdjNWrBeSFbNLPYq122y1A6dfkpl9oPYzNR0bA4hVTvciewG3r6+8jtxK79IyGSRyI6D/pkmgeMwnkvDD753ZFa4OStHaNw" ++
    "cz1wcLbeO67SRYj73YnOZKVYLhmciLyxwYgYiiu0CcpqeI5eWC9asw==";

/// `openssl pkeyutl -encrypt -pkeyopt rsa_padding_mode:oaep -pkeyopt rsa_oaep_md:sha256
/// -pkeyopt rsa_mgf1_md:sha256` de "mensagem-de-teste-do-qr" com a pública dela.
const test_cipher_b64 = "IdOM0ZZBG6psKjryF3ooksjvFEpDHCIY9Xp9vpwr4FteOI4jpOx+VvbUuXR/Ub6tTMZzuUGpmuUjlDfyQaKtYURASC5UYJtz1RbKkCMjnW6DwhJZU83bfpiPfrZIxjxoMlDHqwvdlbcv0LDpvqARt+b5rpoVaJuRqR+CB9lJ9a3d1MXUC5Mt/bL9cqb3H8/YTIQpPZGI02icWMreKPESC/RjUJoaMdlk+BwKfAqq/3QY767Dh/YjMTPIZBfFjiVZU2v27BIzDhJSnion6To8nPOcSiDGOb3q/cqFa5n0nTjgd2eRfngV7foYbc/2lPTT9HO5mrBPDwFVEcsc3stXog==";

fn b64(out: []u8, text: []const u8) []u8 {
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(text) catch unreachable;
    dec.decode(out[0..n], text) catch unreachable;
    return out[0..n];
}

test "qr login: RSA-OAEP SHA-256 igual ao do OpenSSL e ida e volta com uma chave nova" {
    // Sem o OpenSSL ligado no teste, nada daqui é nem compilado.
    if (@import("tls_test").on) try rsaTest() else return error.SkipZigTest;
}

fn rsaTest() !void {
    const proto = @import("remote_auth_proto.zig");
    // A chave fixa: decifra o que o `openssl pkeyutl` cifrou com OAEP-SHA-256.
    var kb: [1300]u8 = undefined;
    const der = b64(&kb, test_key_b64);
    var p: ?[*]const u8 = der.ptr;
    const pk = d2i_AutoPrivateKey(null, &p, @intCast(der.len)) orelse return error.KeyNotLoaded;
    const k: Key = .{ .pkey = pk };
    defer k.deinit();
    var cb: [block]u8 = undefined;
    const cipher = b64(&cb, test_cipher_b64);
    var out: [block]u8 = undefined;
    try std.testing.expectEqualStrings("mensagem-de-teste-do-qr", k.decrypt(cipher, &out).?);
    // A pública que sai é a mesma do teste da impressão digital.
    var sb: [600]u8 = undefined;
    var pb: [400]u8 = undefined;
    try std.testing.expectEqualSlices(u8, proto.decode(&pb, proto.test_spki_b64).?, k.spki(&sb).?);
    // Um bit trocado não passa no enchimento; um bloco curto nem tenta.
    var bad = cb;
    bad[100] ^= 1;
    try std.testing.expect(k.decrypt(&bad, &out) == null);
    try std.testing.expect(k.decrypt(cipher[0..200], &out) == null);

    // Uma chave nova: a pública volta do DER, cifra, e a privada decifra.
    const fresh = Key.generate() orelse return error.KeygenFailed;
    defer fresh.deinit();
    const pub_der = fresh.spki(&sb).?;
    var pp: ?[*]const u8 = pub_der.ptr;
    const pubk = d2i_PUBKEY(null, &pp, @intCast(pub_der.len)) orelse return error.KeyNotLoaded;
    defer EVP_PKEY_free(pubk);
    const ctx = EVP_PKEY_CTX_new(pubk, null) orelse return error.NoCtx;
    defer EVP_PKEY_CTX_free(ctx);
    try std.testing.expect(EVP_PKEY_encrypt_init(ctx) > 0 and oaep(ctx));
    const msg = "outra-mensagem-de-teste";
    var enc: [block]u8 = undefined;
    var n: usize = enc.len;
    try std.testing.expect(EVP_PKEY_encrypt(ctx, &enc, &n, msg.ptr, msg.len) > 0);
    try std.testing.expectEqualStrings(msg, fresh.decrypt(enc[0..n], &out).?);
    // A outra chave não abre.
    try std.testing.expect(k.decrypt(enc[0..n], &out) == null);
}
