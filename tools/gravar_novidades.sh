#!/usr/bin/env bash
# Grava os clipes do cartão "O que há de novo" (src/core/novidades.kdl) sem abrir janela:
# cada linha de tools/novidades/<versão>.txt é um roteiro de cena (app_cena.zig) que o app
# roda na demonstração, fora da tela, com o gravador ligado entre `grava` e `para`
# (LARPER_RECORD). Os quadros viram um WebP animado de 640 px de largura, em loop, com a
# duração de verdade de cada quadro (tempos.txt), em docs/novidades/<versão>/<clipe>-<en|pt>.webp,
# que o site publica e o app baixa quando o cartão abre.
#
# Uso: tools/gravar_novidades.sh [versão] [clipe...]
#   LARPER_BIN   o executável (precisa do robô do QA: -Dqa=true; o de debug também serve, mas
#                desenha devagar e o clipe sai com menos quadros); padrão: .zig-cache/qa/bin/larpercord
#   LANGS        os idiomas (padrão: "en pt")
#   FPS          quadros por segundo do clipe (padrão: 15)
#   QUALIDADE    a qualidade do WebP, 0 a 100 (padrão: 55)
#   MAX_S        o teto de segundos de um clipe (padrão: 8)
#   QAENV        o ambiente isolado que roda o app (padrão: ../qaenv-wt.sh, se existir)
#   REGISTROS    uma pasta para guardar o registro de cada gravação (cena: quando cada passo
#                começou e as marcas que não apareceram)
#
# No roteiro, {pt|en} vira o texto do idioma gravado (para as marcas com o rótulo traduzido).
# Precisa de img2webp (libwebp) ou, sem ele, ffmpeg com libwebp.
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
langs="${LANGS:-en pt}"
fps="${FPS:-15}"
q="${QUALIDADE:-55}"
max_s="${MAX_S:-8}"
qaenv="${QAENV:-}"
[ -z "$qaenv" ] && [ -x "$root/../qaenv-wt.sh" ] && qaenv="$root/../qaenv-wt.sh"
out="$root/docs/novidades/$versao"
mkdir -p "$out"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/gravar-novidades.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Os quadros (NNNN.png e tempos.txt) viram o WebP: cada quadro dura até o próximo.
webp() {
    local dir="$1" dest="$2"
    python3 -I - "$dir" "$fps" "$max_s" >"$dir/lista.txt" <<'EOF'
import sys
from pathlib import Path
d, fps, max_s = Path(sys.argv[1]), float(sys.argv[2]), float(sys.argv[3])
rows = [l.split() for l in (d / "tempos.txt").read_text().splitlines() if l.strip()]
t = [(name, int(ms)) for name, ms in rows]
print("ffconcat version 1.0")
total = 0.0
for i, (name, ms) in enumerate(t):
    nxt = t[i + 1][1] if i + 1 < len(t) else ms + int(1000 / fps)
    dur = max(nxt - ms, 1) / 1000
    if total + dur > max_s:
        dur = max(max_s - total, 0)
    if dur <= 0:
        break
    total += dur
    print(f"file '{name}'\nduration {dur:.3f}")
print(f"file '{name}'")
EOF
    if command -v img2webp >/dev/null; then
        # Os quadros no tamanho final e o tempo de cada um em milissegundos.
        local args=()
        while read -r f ms; do
            magick "$dir/$f" -resize '640x>' "$dir/r-${f%.*}.png"
            args+=(-d "$ms" "$dir/r-${f%.*}.png")
        done < <(python3 -I - "$dir/lista.txt" <<'EOF'
import sys
lines = open(sys.argv[1]).read().split("\n")
f = None
for l in lines:
    if l.startswith("file "): f = l[6:-1]
    elif l.startswith("duration ") and f: print(f, max(int(float(l[9:]) * 1000), 1))
EOF
)
        img2webp -loop 0 -lossy -q "$q" -m 6 -mixed "${args[@]}" -o "$dest" >/dev/null
    else
        ffmpeg -y -nostdin -hide_banner -loglevel error -f concat -safe 0 -i "$dir/lista.txt" \
            -vf "fps=$fps,scale='min(640,iw)':-2:flags=lanczos" \
            -c:v libwebp_anim -lossless 0 -q:v "$q" -compression_level 6 -loop 0 -an "$dest" 2>"$dir/ffmpeg.txt"
    fi
}

trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    printf '%s' "${s%"${s##*[![:space:]]}"}"
}

feitos=()
# (O `read` deixa o resto da linha, com os `|` de {pt|en}, no último campo.)
while IFS='|' read -r clipe args roteiro; do
    clipe="$(trim "$clipe")"
    [ -z "$clipe" ] || [[ "$clipe" == \#* ]] && continue
    if [ $# -gt 0 ] && [[ " $* " != *" $clipe "* ]]; then continue; fi
    args="$(trim "$args")"
    roteiro="$(trim "$roteiro")"
    for lang in $langs; do
        # {pt|en}: o texto do idioma.
        r="$(LANG_REC="$lang" python3 -I -c 'import os,re,sys; l=os.environ["LANG_REC"]; print(re.sub(r"\{([^|{}]*)\|([^|{}]*)\}", lambda m: m.group(1) if l=="pt" else m.group(2), sys.argv[1]))' "$roteiro")"
        w="$tmp/$clipe-$lang"
        mkdir -p "$w/quadros" "$w/env" "$w/run"
        # Cada clipe num ambiente novo: sem configurações, sem cache, sem rede.
        # shellcheck disable=SC2086
        (cd "$w/run" && QA_ENV_DIR="$w/env" LARPER_SCENE="roteiro:$r" LARPER_RECORD="$w/quadros" \
            LARPER_RECORD_FPS=20 timeout 300 ${qaenv:+"$qaenv"} "$bin" --demo --lang "$lang" --theme classico --mode escuro $args --shot "$w/fim.png" \
            >"$w/log.txt" 2>&1) || true
        [ -n "${REGISTROS:-}" ] && mkdir -p "$REGISTROS" && cp "$w/log.txt" "$REGISTROS/$clipe-$lang.txt"
        n=$(find "$w/quadros" -name '*.bmp' | wc -l)
        if [ "$n" -lt 10 ] || [ ! -s "$w/quadros/tempos.txt" ]; then
            echo "$clipe-$lang: só $n quadros (veja $w/log.txt)" >&2
            tail -5 "$w/log.txt" >&2 || true
            continue
        fi
        webp "$w/quadros" "$out/$clipe-$lang.webp"
        size=$(stat -c %s "$out/$clipe-$lang.webp")
        dur=$(awk 'END {print $2/1000}' "$w/quadros/tempos.txt")
        printf '%-24s %4d quadros  %5.1f s  %4d KB\n' "$clipe-$lang.webp" "$n" "$dur" $((size / 1024))
        feitos+=("$clipe-$lang")
        rm -rf "$w"
    done
done <"$roteiros"
echo "${#feitos[@]} clipes em $out"
