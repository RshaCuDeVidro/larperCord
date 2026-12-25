#!/usr/bin/env bash
# Os arquivos grandes de verdade do QA da compressão, em qa-out/comprimir (com o ffmpeg do
# sistema): uma foto JPEG deitada pelo Exif e com GPS, um PNG com transparência, um GIF
# animado com transparência, vídeos e um arquivo que só finge ser vídeo. Guarda também os
# SHA-256, para conferir no fim que nenhum original mudou.
set -euo pipefail
cd "$(dirname "$0")/.."
d=qa-out/comprimir
rm -rf "$d" && mkdir -p "$d"
ff() { ffmpeg -nostdin -v error -y "$@"; }
# Ruído em cima de um desenho: não comprime bem, então passa do limite.
ff -f lavfi -i "testsrc2=s=6000x4000,noise=alls=60:allf=t" -frames:v 1 -q:v 1 -qmin 1 -pix_fmt yuvj444p "$d/crua.jpg"
python3 -I - "$d/crua.jpg" "$d/Foto da praia.jpg" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
# Orientação 6 (girar 90° para a direita) e uma latitude.
def e(tag, tipo, n, v): return struct.pack("<HHI", tag, tipo, n) + v
ifd0 = struct.pack("<H", 2) + e(0x112, 3, 1, struct.pack("<HH", 6, 0)) + e(0x8825, 4, 1, struct.pack("<I", 38)) + struct.pack("<I", 0)
gps = struct.pack("<H", 2) + e(1, 2, 2, b"S\0\0\0") + e(2, 5, 3, struct.pack("<I", 68)) + struct.pack("<I", 0)
tiff = b"II*\0" + struct.pack("<I", 8) + ifd0 + gps + struct.pack("<6I", 23, 1, 33, 1, 1234, 100)
seg = b"Exif\0\0" + tiff
open(sys.argv[2], "wb").write(b[:2] + b"\xff\xe1" + struct.pack(">H", len(seg) + 2) + seg + b[2:])
PY
rm "$d/crua.jpg"
ff -f lavfi -i "testsrc2=s=3200x2400,noise=alls=70:allf=t,format=rgba,geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='if(lt(hypot(X-1600,Y-1200),1100),255,0)'" -frames:v 1 "$d/vazada.png"
ff -f lavfi -i "testsrc2=s=800x600:r=20:d=6,noise=alls=60:allf=t,format=rgba,geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='if(lt(hypot(X-400,Y-300),280),255,0)',split[a][b];[a]palettegen[p];[b][p]paletteuse=dither=none" -t 6 "$d/anima.gif"
ff -f lavfi -i "testsrc2=s=1920x1080:r=60:d=20,noise=alls=25:allf=t" -f lavfi -i "sine=f=440:d=20" -metadata location="-23.55-046.63/" -c:v libx264 -preset ultrafast -b:v 40M -c:a aac "$d/-clipe grande.mp4"
ff -f lavfi -i "testsrc2=s=640x360:r=30:d=6" -f lavfi -i "sine=f=300:d=6" -c:v libx264 -preset ultrafast -b:v 2M -c:a aac "$d/curto.mp4"
# Um .mp4 só no nome e no começo (o resto é lixo), acima do limite.
{ printf '\0\0\0\030ftypisom\0\0\0\0isommp42'; head -c 23000000 /dev/urandom; } > "$d/quebrado.mp4"
head -c 23000000 /dev/urandom > "$d/dados.bin"
(cd "$d" && sha256sum -- * > ../comprimir.sha256)
ls -l "$d"
