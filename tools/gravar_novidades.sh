#!/usr/bin/env bash
# Grava os clipes do cartão "O que há de novo" (src/core/novidades.kdl) sem abrir janela:
# cada linha de tools/novidades/<versão>.txt é um roteiro de cena (app_cena.zig) que o app
# roda na demonstração, fora da tela, com o gravador ligado entre `grava` e `para`
# (LARPER_RECORD).
#
# Todo clipe sai do mesmo tamanho (LARGURA×ALTURA, 960×540 por padrão, 16:9), nítido:
# o recorte do `grava:x,y,w,h` (em pontos, na janela de 1280×720 pontos) tem essa
# proporção, e o app roda na densidade que faz o recorte dar exatamente LARGURA×ALTURA
# pixels (a escala da interface d = LARGURA/w, de 5 em 5% entre 0,75 e 2: a janela
# inteira sai com d = 0,75, um recorte de 800×450 com d = 1,2). O texto é desenhado já no
# tamanho final, sem ampliar nem reduzir depois. A janela nasce com os pixels certos
# (LARPER_JANELA): fora da tela, o SDL não refaz o quadro de uma janela que muda de tamanho.
#
# A 30 quadros por segundo, no relógio de mentira da gravação (core/relogio_gravacao.zig):
# cada quadro desenhado é um quadro do clipe, por mais devagar que o app desenhe fora da
# tela. O WebP animado é sem perdas (o libwebp do ffmpeg, libwebp_anim -lossless 1), e os
# quadros iguais viram um só, mais longo (as partes paradas quase não pesam). Sai em
# docs/novidades/<versão>/<clipe>-<en|pt>.webp, que o site publica e o app baixa quando o
# cartão abre.
#
# Uso: tools/gravar_novidades.sh [versão] [clipe...]
#   LARPER_BIN   o executável (precisa do robô do QA: -Dqa=true; o de debug também serve,
#                só demora mais); padrão: .zig-cache/qa/bin/larpercord
#   LANGS        os idiomas (padrão: "en pt")
#   LARGURA, ALTURA  o tamanho dos clipes (padrão: 960 e 540)
#   JANELA       o tamanho da janela do app, em pontos (padrão: 1280,720)
#   FPS          quadros por segundo (padrão: 30; `@fps=N` na coluna dos argumentos muda
#                só aquele clipe)
#   MAX_S        o teto de segundos de um clipe (padrão: 12)
#   RASCUNHO     1: comprime rápido (uns 5% maior), para acertar os roteiros
#   MAXIMO       1: o esforço máximo do libwebp (uns 4% menor que o padrão, mas quatro a
#                oito vezes mais demorado: numa máquina ocupada, uns 10 minutos por clipe)
#   QAENV        o ambiente isolado que roda o app (padrão: ../qaenv-wt.sh, se existir)
#   REGISTROS    uma pasta para guardar o registro de cada gravação (cena: quando cada passo
#                começou e as marcas que não apareceram)
#   FOLHAS       uma pasta para a folha de contato de cada clipe (8 quadros espalhados
#                numa grade, para conferir sem abrir o WebP)
#   TMPDIR       onde os quadros ficam enquanto o clipe é montado (padrão: .zig-cache/,
#                uns 700 MB por clipe de 10 s)
#
# No roteiro, {pt|en} vira o texto do idioma gravado (para as marcas com o rótulo traduzido),
# e {raiz} a pasta do repositório (`anexa:{raiz}/tools/novidades/...`).
# Precisa de ffmpeg com libwebp; a folha de contato usa o ImageMagick.
set -euo pipefail
# Números com ponto (o printf e o awk de um sistema em português usariam vírgula).
export LC_ALL=C
cd "$(dirname "$0")/.."
root="$PWD"
versao="${1:-0.8.1}"
shift || true
roteiros="tools/novidades/$versao.txt"
[ -f "$roteiros" ] || { echo "sem $roteiros" >&2; exit 2; }
bin="${LARPER_BIN:-$root/.zig-cache/qa/bin/larpercord}"
[ -x "$bin" ] || { echo "sem o executável $bin (LARPER_BIN)" >&2; exit 2; }
command -v ffmpeg >/dev/null || { echo "sem o ffmpeg" >&2; exit 2; }
langs="${LANGS:-en pt}"
largura="${LARGURA:-960}"
altura="${ALTURA:-540}"
janela="${JANELA:-1280,720}"
fps_padrao="${FPS:-30}"
max_s="${MAX_S:-12}"
if [ "${RASCUNHO:-0}" = 1 ]; then
    esforco="-compression_level 4 -quality 75"
elif [ "${MAXIMO:-0}" = 1 ]; then
    esforco="-compression_level 6 -quality 100"
else
    esforco="-compression_level 5 -quality 100"
fi
qaenv="${QAENV:-}"
[ -z "$qaenv" ] && [ -x "$root/../qaenv-wt.sh" ] && qaenv="$root/../qaenv-wt.sh"
# Sem o ambiente isolado, o app usaria as pastas de verdade (e poderia abrir janela).
[ -n "$qaenv" ] || { echo "sem o ambiente isolado (QAENV)" >&2; exit 2; }
out="$root/docs/novidades/$versao"
mkdir -p "$out"
tmp_base="${TMPDIR:-$root/.zig-cache}"
mkdir -p "$tmp_base"
tmp="$(mktemp -d "$tmp_base/gravar-novidades.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
[ -n "${FOLHAS:-}" ] && mkdir -p "$FOLHAS"

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# A densidade do recorte do roteiro: "d" (a escala da interface) ou um erro dizendo o
# recorte certo.
densidade() {
    python3 -I - "$1" "$largura" "$altura" "$janela" <<'EOF'
import re, sys
roteiro, W, H = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
JW, JH = (float(v) for v in sys.argv[4].split(","))
m = re.search(r"(?:^|\+)grava:([0-9.]+),([0-9.]+),([0-9.]+),([0-9.]+)(?:\+|$)", roteiro)
if not m:
    sys.exit("sem grava:x,y,w,h no roteiro (o clipe precisa de um recorte com a proporção %dx%d)" % (W, H))
x, y, w, h = map(float, m.groups())
d = W / w
passo = round(d * 20) / 20
if abs(d - passo) > 0.002 or not (0.75 <= passo <= 2):
    certos = ", ".join("%.6gx%.6g (d=%g)" % (W / (k / 20), H / (k / 20), k / 20) for k in range(15, 41))
    sys.exit("recorte %gx%g: a largura dá a escala %.4f; use uma destas larguras: %s" % (w, h, d, certos))
if abs(h * passo - H) > 1:
    sys.exit("recorte %gx%g: a altura tem que ser %g (a proporção %dx%d)" % (w, h, H / passo, W, H))
if x + w > JW + 0.5 or y + h > JH + 0.5:
    sys.exit("recorte %g,%g,%g,%g sai da janela de %gx%g" % (x, y, w, h, JW, JH))
print("%g" % passo)
EOF
}

# Os quadros (NNNN.bmp, um a cada 1/fps de segundo) viram o WebP sem perdas.
webp() {
    local dir="$1" dest="$2" fps="$3"
    # (O BMP do SDL pode vir com o alfa zerado: passa por RGB antes, e o clipe é opaco.)
    ffmpeg -y -nostdin -hide_banner -loglevel error -framerate "$fps" -start_number 0 -i "$dir/%04d.bmp" \
        -vf "scale=${largura}:${altura}:flags=lanczos,format=rgb24,format=bgra" \
        -c:v libwebp_anim -lossless 1 $esforco -loop 0 -an "$dest" 2>"$dir/ffmpeg.txt" || {
        cat "$dir/ffmpeg.txt" >&2
        return 1
    }
}

# A folha de contato: 8 quadros espalhados (do primeiro ao último), 4 por linha, com o
# segundo de cada um.
folha() {
    local dir="$1" dest="$2" fps="$3" n="$4"
    local args=() i k
    for i in 0 1 2 3 4 5 6 7; do
        k=$(( i * (n - 1) / 7 ))
        args+=(-label "$(awk -v k="$k" -v f="$fps" 'BEGIN { printf "%.1f s", k / f }')" "$(printf '%s/%04d.bmp' "$dir" "$k")")
    done
    magick montage "${args[@]}" -tile 4x2 -geometry "480x300+6+6" -background '#1b1c1f' -fill '#e8e8ea' -pointsize 15 "$dest"
}

feitos=()
declare -A total_lang=()
# (O `read` deixa o resto da linha, com os `|` de {pt|en}, no último campo.)
while IFS='|' read -r clipe args roteiro; do
    clipe="$(trim "$clipe")"
    [ -z "$clipe" ] || [[ "$clipe" == \#* ]] && continue
    if [ $# -gt 0 ] && [[ " $* " != *" $clipe "* ]]; then continue; fi
    args="$(trim "$args")"
    roteiro="$(trim "$roteiro")"
    # `@fps=N` na coluna dos argumentos é do gravador, não do app.
    fps="$fps_padrao"
    app_args=()
    for a in $args; do
        case "$a" in
            @fps=*) fps="${a#@fps=}" ;;
            *) app_args+=("$a") ;;
        esac
    done
    d="$(densidade "$roteiro")" || { echo "$clipe: $d" >&2; exit 1; }
    for lang in $langs; do
        # {pt|en}: o texto do idioma.
        # {raiz}: a pasta do repositório (os arquivos que o roteiro anexa, em tools/novidades/).
        r="$(LANG_REC="$lang" RAIZ="$root" python3 -I -c 'import os,re,sys; l=os.environ["LANG_REC"]; s=sys.argv[1].replace("{raiz}", os.environ["RAIZ"]); print(re.sub(r"\{([^|{}]*)\|([^|{}]*)\}", lambda m: m.group(1) if l=="pt" else m.group(2), s))' "$roteiro")"
        # A densidade do clipe antes de tudo; a janela já nasce com os pixels dela
        # (LARPER_JANELA: a janela em pontos vezes a densidade).
        r="escala:$d+$r"
        px="$(awk -v j="$janela" -v d="$d" 'BEGIN { split(j, a, ","); printf "%dx%d", a[1] * d + 0.5, a[2] * d + 0.5 }')"
        w="$tmp/$clipe-$lang"
        mkdir -p "$w/quadros" "$w/env" "$w/run"
        # Cada clipe num ambiente novo: sem configurações, sem cache, sem rede.
        (cd "$w/run" && QA_ENV_DIR="$w/env" LARPER_SCENE="roteiro:$r" LARPER_RECORD="$w/quadros" LARPER_JANELA="$px" \
            LARPER_RECORD_FPS="$fps" LARPER_RECORD_FRAMES=$(( fps * max_s )) \
            timeout 600 "$qaenv" "$bin" --demo --lang "$lang" --theme classico --mode escuro "${app_args[@]}" --shot "$w/fim.png" \
            >"$w/log.txt" 2>&1) || true
        [ -n "${REGISTROS:-}" ] && mkdir -p "$REGISTROS" && cp "$w/log.txt" "$REGISTROS/$clipe-$lang.txt"
        n=$(find "$w/quadros" -name '*.bmp' | wc -l)
        if [ "$n" -lt 10 ]; then
            echo "$clipe-$lang: só $n quadros (veja $w/log.txt)" >&2
            tail -5 "$w/log.txt" >&2 || true
            continue
        fi
        grep -h "não apareceu" "$w/log.txt" | sed "s/^/$clipe-$lang: /" >&2 || true
        webp "$w/quadros" "$out/$clipe-$lang.webp" "$fps" || { echo "$clipe-$lang: o WebP não saiu" >&2; continue; }
        [ -n "${FOLHAS:-}" ] && folha "$w/quadros" "$FOLHAS/$clipe-$lang.png" "$fps" "$n"
        size=$(stat -c %s "$out/$clipe-$lang.webp")
        total_lang[$lang]=$(( ${total_lang[$lang]:-0} + size ))
        printf '%-28s %4d quadros  %5.1f s  d=%-4s %5d KB\n' "$clipe-$lang.webp" "$n" "$(awk -v n="$n" -v f="$fps" 'BEGIN { print n / f }')" "$d" $((size / 1024))
        feitos+=("$clipe-$lang")
        rm -rf "$w"
    done
done <"$roteiros"
for lang in "${!total_lang[@]}"; do
    printf 'total %s: %d KB\n' "$lang" $(( total_lang[$lang] / 1024 ))
done
echo "${#feitos[@]} clipes em $out"
