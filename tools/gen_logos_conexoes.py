#!/usr/bin/env python3
"""Gera os logotipos das contas ligadas (o perfil e Configurações → Conexões).

Os desenhos vêm do Simple Icons (CC0-1.0), pelo pacote simple-icons-font do npm, na versão
fixa abaixo (conferida pelo sha256). Só roda à mão, quando o Discord passar a mandar um
serviço novo ou para trocar de versão; o app não usa a rede para isso. Baixe o pacote numa
pasta vazia e passe o caminho (o script lê o .tgz sem extrair nada no disco):

  curl -o simple-icons-font-16.39.0.tgz \\
    https://registry.npmjs.org/simple-icons-font/-/simple-icons-font-16.39.0.tgz

Uso: python3 -I tools/gen_logos_conexoes.py <simple-icons-font-16.39.0.tgz>

Escreve:
  third_party/simple-icons/logos-conexoes.ttf  só os logotipos daqui, de U+E000 em diante
                                               (a ordem de LOGOS, sem os repetidos)
  third_party/simple-icons/LICENSE.md          a licença do pacote
  src/ui/logos_conexoes_dados.zig              o tipo do Discord, a letra na fonte e a cor
                                               da marca

Precisa do fontTools (pacote python-fonttools, ou pip num venv fora da pasta pessoal).
Rodar duas vezes dá o mesmo arquivo, byte a byte.
"""
import hashlib
import io
import json
import sys
import tarfile
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._c_m_a_p import CmapSubtable

VERSAO = "16.39.0"
SHA256 = "b72f7f82960936b6b614f14777115f729c1e59a68125d1d1ed72c45d7647bdfc"
URL = f"https://registry.npmjs.org/simple-icons-font/-/simple-icons-font-{VERSAO}.tgz"

# O `type` de cada conta ligada (docs.discord.food, Connection Type) e o desenho dele no Simple
# Icons. Os que não têm desenho lá ficam de fora e o app mostra a letra num quadrado:
# amazon-music, contacts, domain (um globo), skype e xbox.
LOGOS = [
    ("battlenet", "battledotnet"),
    ("bluesky", "bluesky"),
    ("bungie", "bungie"),
    ("crunchyroll", "crunchyroll"),
    ("ebay", "ebay"),
    ("epicgames", "epicgames"),
    ("facebook", "facebook"),
    ("github", "github"),
    ("instagram", "instagram"),
    ("leagueoflegends", "leagueoflegends"),
    ("mastodon", "mastodon"),
    ("paypal", "paypal"),
    ("playstation", "playstation"),
    ("playstation-stg", "playstation"),
    ("reddit", "reddit"),
    ("roblox", "roblox"),
    ("riotgames", "riotgames"),
    ("samsung", "samsung"),
    ("soundcloud", "soundcloud"),
    ("spotify", "spotify"),
    ("steam", "steam"),
    ("tiktok", "tiktok"),
    ("twitch", "twitch"),
    ("twitter", "x"),
    ("youtube", "youtube"),
]
PRIMEIRA = 0xE000

root = Path(__file__).resolve().parent.parent
saida_ttf = root / "third_party" / "simple-icons" / "logos-conexoes.ttf"
saida_lic = root / "third_party" / "simple-icons" / "LICENSE.md"
saida_zig = root / "src" / "ui" / "logos_conexoes_dados.zig"


def ler_pacote(tgz):
    dados = Path(tgz).read_bytes()
    soma = hashlib.sha256(dados).hexdigest()
    if soma != SHA256:
        sys.exit(f"{tgz}: sha256 {soma}, esperado {SHA256} (o pacote {VERSAO} de {URL})")
    out = {}
    with tarfile.open(fileobj=io.BytesIO(dados), mode="r:gz") as tar:
        for nome in ("package/package.json", "package/LICENSE.md", "package/font/SimpleIcons.ttf", "package/font/simple-icons.json"):
            membro = tar.getmember(nome)
            if not membro.isfile():
                sys.exit(f"{nome} não é um arquivo no pacote")
            out[nome.split("/")[-1]] = tar.extractfile(membro).read()
    versao = json.loads(out["package.json"])["version"]
    if versao != VERSAO:
        sys.exit(f"o pacote diz a versão {versao}, esperada {VERSAO}")
    return out


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    pac = ler_pacote(sys.argv[1])
    icones = {i["slug"]: i for i in json.loads(pac["simple-icons.json"])}

    # Um desenho por slug, na ordem da lista: a letra de cada um é PRIMEIRA + a posição.
    slugs = []
    for _, slug in LOGOS:
        if slug not in icones:
            sys.exit(f"o Simple Icons {VERSAO} não tem mais o {slug}")
        if slug not in slugs:
            slugs.append(slug)
    letra = {slug: PRIMEIRA + i for i, slug in enumerate(slugs)}

    fonte = TTFont(io.BytesIO(pac["SimpleIcons.ttf"]))
    cmap = fonte.getBestCmap()
    glifo = {}
    for slug in slugs:
        cp = int(icones[slug]["code"], 16)
        if cp not in cmap:
            sys.exit(f"{slug}: U+{cp:04X} não está na fonte")
        glifo[slug] = cmap[cp]

    opcoes = subset.Options()
    opcoes.layout_features = []
    opcoes.drop_tables += ["GSUB", "GPOS", "GDEF"]
    opcoes.hinting = False
    opcoes.glyph_names = False
    opcoes.notdef_outline = False
    opcoes.name_IDs = [0, 1, 2, 3, 4, 5, 6]
    sub = subset.Subsetter(opcoes)
    sub.populate(glyphs=list(glifo.values()))
    sub.subset(fonte)

    # As letras de antes mudam a cada versão (seguem a ordem alfabética de todos os ícones):
    # aqui cada desenho ganha a sua, fixa, e o app não depende da numeração de lá.
    mapa = {letra[slug]: glifo[slug] for slug in slugs}
    tabelas = []
    for plataforma, codificacao in ((0, 3), (3, 1)):
        t = CmapSubtable.newSubtable(4)
        t.platformID, t.platEncID, t.language = plataforma, codificacao, 0
        t.cmap = dict(mapa)
        tabelas.append(t)
    fonte["cmap"].tables = tabelas
    os2 = fonte["OS/2"]
    os2.usFirstCharIndex = min(mapa)
    os2.usLastCharIndex = max(mapa)
    os2.recalcUnicodeRanges(fonte)
    # Sem a hora da geração dentro: o mesmo pacote dá o mesmo arquivo.
    fonte.recalcTimestamp = False
    buf = io.BytesIO()
    fonte.save(buf)
    saida_ttf.parent.mkdir(parents=True, exist_ok=True)
    saida_ttf.write_bytes(buf.getvalue())
    saida_lic.write_bytes(pac["LICENSE.md"])

    linhas = [
        f"//! Gerado por tools/gen_logos_conexoes.py a partir do Simple Icons {VERSAO} (CC0-1.0,",
        "//! third_party/simple-icons): não editar à mão. O tipo da conta ligada no Discord, a letra",
        "//! do logotipo em third_party/simple-icons/logos-conexoes.ttf e a cor da marca.",
        "",
        f'pub const versao = "{VERSAO}";',
        "",
        "pub const Logo = struct { tipo: []const u8, cp: u21, cor: u24 };",
        "",
        "pub const logos = [_]Logo{",
    ]
    for tipo, slug in LOGOS:
        ic = icones[slug]
        linhas.append(f'    .{{ .tipo = "{tipo}", .cp = 0x{letra[slug]:04X}, .cor = 0x{ic["hex"].upper()} }}, // {ic["title"]}')
    linhas += ["};", "", f"/// Quantos desenhos a fonte tem (U+{PRIMEIRA:04X} em diante).", f"pub const desenhos = {len(slugs)};", ""]
    saida_zig.write_text("\n".join(linhas), encoding="utf-8")
    print(f"{saida_ttf.relative_to(root)}: {len(slugs)} desenhos, {saida_ttf.stat().st_size} bytes")


if __name__ == "__main__":
    main()
