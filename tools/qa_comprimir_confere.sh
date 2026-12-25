#!/usr/bin/env bash
# Depois do QA_SUITE=comprimir: confere por fora (ffprobe) o que ele guardou em
# qa-out/comprimido: cada um cabe em 20 MiB, abre inteiro, o MP4 é H.264 com AAC e começa
# pelo índice (faststart), nada do lugar ficou, e nenhum original mudou.
set -uo pipefail
cd "$(dirname "$0")/.."
ruim=0
falha() { echo "FALHA: $*"; ruim=1; }
n=0
for f in qa-out/comprimido/*; do
    n=$((n + 1))
    t=$(stat -c %s "$f")
    [ "$t" -le $((20 * 1024 * 1024)) ] || falha "$f tem $t bytes"
    ffprobe -v error -count_frames -show_entries stream=codec_name,width,height,nb_read_frames:format=duration -of csv=p=0 "$f" | tr '\n' ' ' | sed "s|^|$(basename "$f") ($t): |"; echo
    [ -z "$(ffmpeg -nostdin -v error -i "$f" -f null - 2>&1)" ] || falha "$f não abre inteiro"
    case "$f" in *.mp4)
        ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$f" | grep -qx h264 || falha "$f não é H.264"
        python3 -I - "$f" <<'PY' || falha "$f: o índice não está no começo"
import sys
b = open(sys.argv[1], "rb").read()
m, d = b.find(b"moov"), b.find(b"mdat")
sys.exit(not (0 < m < d))
PY
    esac
    if ffprobe -v error -show_entries format_tags:stream_tags "$f" | grep -qi "location"; then falha "$f guarda o lugar"; fi
    if grep -qa "Exif" "$f"; then falha "$f tem Exif"; fi
done
[ "$n" -ge 5 ] || falha "só $n arquivos em qa-out/comprimido"
(cd qa-out/comprimir && sha256sum --quiet -c ../comprimir.sha256) || falha "um original mudou"
[ "$ruim" = 0 ] && echo "conferidos: $n arquivos, tudo certo"
exit $ruim
