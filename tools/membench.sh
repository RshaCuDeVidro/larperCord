#!/usr/bin/env bash
# Mede RAM (PSS e só a parte anônima) e CPU parado de cada tema e falha se passar
# do orçamento. Sempre na demonstração (--demo: nunca conecta na conta) e com a
# configuração isolada numa pasta temporária.
#   tools/membench.sh [orçamento_em_MB]   (padrão: 60)
#   LARPER_BIN=caminho  mede esse executável em vez de compilar
#   THEMES="classico terminal"  só esses temas; REPS=3 rodadas de cada
# A janela flutua com tamanho fixo (1280x800): o que entra na tela muda a RAM, e
# num workspace com outras janelas o tamanho variava de uma rodada para outra.
# No Hyprland ela abre num workspace escondido; em outros ambientes ela aparece
# por alguns segundos. O "CPU parado" conta o GIF que a demonstração deixa na tela
# (~2%); com LARPER_NO_PICS=1 no ambiente dá para ver o app sem nada se mexendo.
#
# O modo do CI (--ci) não abre janela nenhuma: SDL fora da tela, sem som nem D-Bus, a casa
# e as configurações numa pasta temporária, sem procurar atualização e com o "O que há de
# novo" já visto. O renderizador é o de software: fora da tela o SDL ainda abre o OpenGL
# da placa quando há uma (e o driver muda a memória anônima), e a máquina do CI não tem
# placa nenhuma; no de software, as duas medem a mesma coisa. E sem o SDL_FRAMEBUFFER_ACCELERATION=0
# o próprio SDL mostra a imagem do renderizador de software numa textura do OpenGL: carregava o
# EGL da placa aqui e o Mesa com o LLVM no CI (o dobro da anônima lá), e nada comparava. Mede só a RAM de cada tema de tools/membench-base.txt e falha quando a
# anônima (Pss_Anon: a que não muda com quantos programas dividem as bibliotecas, então dá
# para comparar a máquina do CI com outra) passa da base da última release mais a folga.
#   tools/membench.sh --ci            confere (o CI roda com LARPER_BIN=zig-out/bin/larpercord)
#   tools/membench.sh --ci --gravar   mede e reescreve a base (como atualizar: no começo dela)
set -euo pipefail
cd "$(dirname "$0")/.."
ci=0
gravar=0
resto=()
for a in "$@"; do
    case "$a" in
        --ci) ci=1 ;;
        --gravar) gravar=1 ;;
        *) resto+=("$a") ;;
    esac
done
set -- "${resto[@]+"${resto[@]}"}"
budget="${1:-60}"
if [ -z "${LARPER_BIN:-}" ]; then zig build -Doptimize=ReleaseFast; fi
bin="${LARPER_BIN:-$PWD/zig-out/bin/larpercord}"

if [ "$ci" = 1 ]; then
    base_file=tools/membench-base.txt
    folga=$(awk '$1 == "folga" {print $2}' "$base_file")
    folga="${folga:-15}"
    themes=$(awk '!/^#/ && NF == 3 {print $1}' "$base_file")
    ver=$("$bin" --version 2>/dev/null | awk '{print $NF}')
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    fail=0
    medidas=""
    printf "%-10s %10s %10s %12s\n" tema "anônima" "RAM (PSS)" "limite"
    for t in $themes; do
        h="$tmp/$t"
        mkdir -p "$h"/{home,config/larpercord,cache,data,state,run,tmp} && chmod 700 "$h/run"
        printf 'settings theme="%s" close_to_tray=#false check_updates=#false whats_new_seen="%s"\n' "$t" "$ver" > "$h/config/larpercord/settings.kdl"
        env -u LARPER_TOKEN -u DISPLAY -u WAYLAND_DISPLAY -u DBUS_SESSION_BUS_ADDRESS -u XDG_CURRENT_DESKTOP \
            SDL_VIDEO_DRIVER=offscreen SDL_AUDIO_DRIVER=dummy LARPER_RENDERER=software SDL_FRAMEBUFFER_ACCELERATION=0 \
            HOME="$h/home" XDG_CONFIG_HOME="$h/config" XDG_CACHE_HOME="$h/cache" XDG_DATA_HOME="$h/data" \
            XDG_STATE_HOME="$h/state" XDG_RUNTIME_DIR="$h/run" TMPDIR="$h/tmp" \
            "$bin" --demo --theme "$t" --no-live >"$h/log" 2>&1 &
        pid=$!
        # O "digitando" da demonstração anima nos primeiros 10 s.
        sleep 12
        if ! kill -0 "$pid" 2>/dev/null; then
            echo "$t: o app fechou antes da medida"; tail -20 "$h/log"; fail=1; continue
        fi
        kb=$(awk '/^Pss:/{print $2}' "/proc/$pid/smaps_rollup")
        anon=$(awk '/^Pss_Anon:/{print $2}' "/proc/$pid/smaps_rollup")
        kill "$pid"; wait "$pid" 2>/dev/null || true
        an=$(awk -v k="$anon" 'BEGIN{printf "%.1f", k/1024}')
        mb=$(awk -v k="$kb" 'BEGIN{printf "%.1f", k/1024}')
        medidas="$medidas$t $an $mb
"
        base=$(awk -v t="$t" '!/^#/ && NF == 3 && $1 == t {print $2}' "$base_file")
        # A folga em %, e no mínimo 3 MB (o tema mais leve oscila mais que 15% dele).
        lim=$(awk -v b="$base" -v f="$folga" 'BEGIN{l = b * (100 + f) / 100; if (l < b + 3) l = b + 3; printf "%.1f", l}')
        printf "%-10s %7s MB %7s MB %9s MB\n" "$t" "$an" "$mb" "$lim"
        if [ "$gravar" = 0 ] && awk -v m="$an" -v l="$lim" 'BEGIN{exit !(m > l)}'; then fail=1; fi
    done
    if [ "$gravar" = 1 ]; then
        [ "$fail" = 0 ] || { echo "nada gravado: um tema não mediu"; exit 1; }
        {
            awk '/^#/ {print; next} {exit}' "$base_file"
            printf 'versao %s\nfolga %s\n# tema  anônima  pss (MB)\n' "$ver" "$folga"
            printf '%s' "$medidas"
        } > "$tmp/base" && mv "$tmp/base" "$base_file"
        echo "base gravada em $base_file ($ver)"
        exit 0
    fi
    [ "$fail" = 0 ] || { echo "a RAM anônima passou da base da última release mais ${folga}% (tools/membench-base.txt)"; exit 1; }
    exit 0
fi
themes="${THEMES:-classico vidro terminal subsolo orbital editorial bolhas zen papel escritorio cupertino}"
reps="${REPS:-1}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/run.sh" <<EOF
#!/bin/sh
echo \$\$ >"\$1"; shift
unset LARPER_TOKEN
export XDG_CONFIG_HOME="$tmp/cfg" XDG_CACHE_HOME="\${XDG_CACHE_HOME:-\$HOME/.cache}"
exec "\$@" >/dev/null 2>&1
EOF
chmod +x "$tmp/run.sh"
fail=0
printf "%-10s %10s %10s %12s\n" tema "RAM (PSS)" "anônima" "CPU parado"
for t in $themes; do
    for _ in $(seq 1 "$reps"); do
        rm -f "$tmp/pid"
        if command -v hyprctl >/dev/null && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
            hyprctl dispatch exec "[workspace special:larper silent; float; size 1280 800] $tmp/run.sh $tmp/pid $bin --demo --theme $t --no-live" >/dev/null
        else
            "$tmp/run.sh" "$tmp/pid" "$bin" --demo --theme "$t" --no-live &
        fi
        for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$tmp/pid" ] && break; sleep 0.2; done
        pid=$(cat "$tmp/pid")
        # O "digitando" da demonstração anima nos primeiros 10 s.
        sleep 12
        t1=$(awk '{print $14+$15}' "/proc/$pid/stat"); sleep 5; t2=$(awk '{print $14+$15}' "/proc/$pid/stat")
        kb=$(awk '/^Pss:/{print $2}' "/proc/$pid/smaps_rollup")
        anon=$(awk '/^Pss_Anon:/{print $2}' "/proc/$pid/smaps_rollup")
        kill "$pid"; sleep 0.7; kill -9 "$pid" 2>/dev/null || true
        mb=$(awk -v k="$kb" 'BEGIN{printf "%.1f", k/1024}')
        an=$(awk -v k="$anon" 'BEGIN{printf "%.1f", k/1024}')
        cpu=$(awk -v d=$((t2 - t1)) 'BEGIN{printf "%.2f", d/5}')
        printf "%-10s %7s MB %7s MB %11s%%\n" "$t" "$mb" "$an" "$cpu"
        if awk -v m="$mb" -v b="$budget" 'BEGIN{exit !(m > b)}'; then fail=1; fi
    done
done
[ "$fail" = 0 ] || { echo "passou do orçamento de ${budget} MB"; exit 1; }
