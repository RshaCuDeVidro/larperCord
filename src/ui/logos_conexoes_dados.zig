//! Gerado por tools/gen_logos_conexoes.py a partir do Simple Icons 16.39.0 (CC0-1.0,
//! third_party/simple-icons): não editar à mão. O tipo da conta ligada no Discord, a letra
//! do logotipo em third_party/simple-icons/logos-conexoes.ttf e a cor da marca.

pub const versao = "16.39.0";

pub const Logo = struct { tipo: []const u8, cp: u21, cor: u24 };

pub const logos = [_]Logo{
    .{ .tipo = "battlenet", .cp = 0xE000, .cor = 0x4381C3 }, // Battle.net
    .{ .tipo = "bluesky", .cp = 0xE001, .cor = 0x1185FE }, // Bluesky
    .{ .tipo = "bungie", .cp = 0xE002, .cor = 0x0075BB }, // Bungie
    .{ .tipo = "crunchyroll", .cp = 0xE003, .cor = 0xFF5E00 }, // Crunchyroll
    .{ .tipo = "ebay", .cp = 0xE004, .cor = 0xE53238 }, // eBay
    .{ .tipo = "epicgames", .cp = 0xE005, .cor = 0x313131 }, // Epic Games
    .{ .tipo = "facebook", .cp = 0xE006, .cor = 0x0866FF }, // Facebook
    .{ .tipo = "github", .cp = 0xE007, .cor = 0x181717 }, // GitHub
    .{ .tipo = "instagram", .cp = 0xE008, .cor = 0xFF0069 }, // Instagram
    .{ .tipo = "leagueoflegends", .cp = 0xE009, .cor = 0xC28F2C }, // League of Legends
    .{ .tipo = "mastodon", .cp = 0xE00A, .cor = 0x6364FF }, // Mastodon
    .{ .tipo = "paypal", .cp = 0xE00B, .cor = 0x002991 }, // PayPal
    .{ .tipo = "playstation", .cp = 0xE00C, .cor = 0x0070D1 }, // PlayStation
    .{ .tipo = "playstation-stg", .cp = 0xE00C, .cor = 0x0070D1 }, // PlayStation
    .{ .tipo = "reddit", .cp = 0xE00D, .cor = 0xFF4500 }, // Reddit
    .{ .tipo = "roblox", .cp = 0xE00E, .cor = 0x000000 }, // Roblox
    .{ .tipo = "riotgames", .cp = 0xE00F, .cor = 0xEB0029 }, // Riot Games
    .{ .tipo = "samsung", .cp = 0xE010, .cor = 0x1428A0 }, // Samsung
    .{ .tipo = "soundcloud", .cp = 0xE011, .cor = 0xFF5500 }, // SoundCloud
    .{ .tipo = "spotify", .cp = 0xE012, .cor = 0x1ED760 }, // Spotify
    .{ .tipo = "steam", .cp = 0xE013, .cor = 0x000000 }, // Steam
    .{ .tipo = "tiktok", .cp = 0xE014, .cor = 0x000000 }, // TikTok
    .{ .tipo = "twitch", .cp = 0xE015, .cor = 0x9146FF }, // Twitch
    .{ .tipo = "twitter", .cp = 0xE016, .cor = 0x000000 }, // X
    .{ .tipo = "youtube", .cp = 0xE017, .cor = 0xFF0000 }, // YouTube
};

/// Quantos desenhos a fonte tem (U+E000 em diante).
pub const desenhos = 24;
