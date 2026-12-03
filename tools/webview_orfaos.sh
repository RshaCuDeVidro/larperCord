#!/usr/bin/env bash
# A janelinha web (src/platform/webview.zig) nunca deixa processo para trás: o WebKitWebProcess,
# o WebKitNetworkProcess e o bwrap dela acabam junto com ela, por qualquer caminho.
#
# Roda num Xvfb só dele (nunca na tela de quem usa), com o ambiente limpo, a janelinha do
# captcha (a página é local; o hCaptcha da chave falsa só mostra um erro de configuração e a
# janelinha fica aberta) e, em cada caso, anota os processos do grupo dela antes e confere
# depois que nenhum sobrou:
#   1. SIGKILL só nela (o app travado ou morto: nada de desmonte);
#   2. SIGKILL no grupo inteiro (o que o app faz depois da graça, platform/webview_proc.zig);
#   3. SIGTERM nela (o desmonte, até 2 s);
#   4. a entrada padrão fechada (o "cancelar" do app; o desmonte, até 2 s);
#   5. o resultado (um proxy morto: a página diz "erro", a janelinha entrega e sai, até 2 s).
#
# Uso: tools/webview_orfaos.sh CAMINHO/DO/larpercord   (Linux, com WebKitGTK, Xvfb e ps)
set -u
BIN=${1:?uso: tools/webview_orfaos.sh CAMINHO/DO/larpercord}
command -v Xvfb >/dev/null || { echo "falta o Xvfb"; exit 2; }
T=$(mktemp -d "${TMPDIR:-/tmp}/webview-orfaos.XXXXXX")
DISP=:$((90 + RANDOM % 9))
Xvfb "$DISP" -screen 0 1280x900x24 -nolisten tcp >/dev/null 2>&1 &
XV=$!
trap 'kill $XV 2>/dev/null; rm -rf "$T"' EXIT
sleep 1
mkdir -p "$T/home" "$T/run" && chmod 700 "$T/run"
E=(env -i PATH=/usr/bin:/bin HOME="$T/home" XDG_RUNTIME_DIR="$T/run" DISPLAY="$DISP" GDK_BACKEND=x11 NO_AT_BRIDGE=1 GTK_A11Y=none LANG=C.UTF-8)
PEDIDO='{"tipo":"captcha","titulo":"teste","escuro":true,"sitekey":"11111111-2222-3333-4444-555555555555","textos":{}}'
MORTO='{"tipo":"captcha","titulo":"teste","escuro":true,"proxy":"http://127.0.0.1:9","sitekey":"11111111-2222-3333-4444-555555555555","textos":{"falhou":"x"}}'
falhas=0

# Os processos do grupo da janelinha (ela faz setsid: o grupo é o PID dela) e os filhos diretos.
anotar() {
    { ps -o pid= -g "$1"; ps -o pid= --ppid "$1"; } 2>/dev/null | tr -d ' ' | sort -u | grep -v "^$1\$"
}

conferir() { # nome, pids
    local nome=$1 vivos=""
    shift
    for p in "$@"; do
        if kill -0 "$p" 2>/dev/null; then vivos="$vivos $p($(tr -d '\0' < /proc/$p/comm 2>/dev/null))"; fi
    done
    if [ -n "$vivos" ]; then
        echo "FALHOU: $nome: sobraram$vivos"
        falhas=$((falhas + 1))
        kill -KILL "$@" 2>/dev/null
    else
        echo "ok: $nome ($# processos da janelinha, nenhum sobrou)"
    fi
}

abrir() { # modo ("arg" ou "entrada"), pedido; deixa o PID em $H (o FIFO da entrada em $F)
    if [ "$1" = entrada ]; then
        F="$T/entrada.$RANDOM"
        mkfifo "$F"
        "${E[@]}" "$BIN" --webview-captcha - < "$F" > "$T/saida" 2>/dev/null &
        H=$!
        exec 9>"$F"
        printf '%s\n' "$2" >&9
    else
        "${E[@]}" "$BIN" --webview-captcha "$2" > "$T/saida" 2>/dev/null < /dev/null &
        H=$!
    fi
    # O WebKit leva uns segundos para subir os processos dele.
    sleep 6
}

esperar_sair() { # pid, ms
    local fim=$(( $(date +%s%3N) + $2 ))
    while kill -0 "$1" 2>/dev/null && [ "$(date +%s%3N)" -lt "$fim" ]; do sleep 0.1; done
    ! kill -0 "$1" 2>/dev/null
}

# 1. SIGKILL só nela.
abrir arg "$PEDIDO"
mapfile -t P < <(anotar "$H")
kill -KILL "$H"; wait "$H" 2>/dev/null
sleep 3
conferir "SIGKILL na janelinha" "${P[@]}"

# 2. SIGKILL no grupo.
abrir arg "$PEDIDO"
mapfile -t P < <(anotar "$H")
kill -KILL -- "-$H"; wait "$H" 2>/dev/null
sleep 1
conferir "SIGKILL no grupo" "${P[@]}"

# 3. SIGTERM: o desmonte.
abrir arg "$PEDIDO"
mapfile -t P < <(anotar "$H")
kill -TERM "$H"
if esperar_sair "$H" 2500; then echo "ok: SIGTERM: saiu sozinha"; else echo "FALHOU: SIGTERM: não saiu em 2,5 s"; falhas=$((falhas + 1)); kill -KILL -- "-$H"; fi
wait "$H" 2>/dev/null
sleep 1
conferir "SIGTERM" "${P[@]}"

# 4. A entrada fechada: o cancelar do app.
abrir entrada "$PEDIDO"
mapfile -t P < <(anotar "$H")
exec 9>&-
if esperar_sair "$H" 2500; then echo "ok: entrada fechada: saiu sozinha"; else echo "FALHOU: entrada fechada: não saiu em 2,5 s"; falhas=$((falhas + 1)); kill -KILL -- "-$H"; fi
wait "$H" 2>/dev/null
[ -s "$T/saida" ] && { echo "FALHOU: entrada fechada: escreveu um resultado"; falhas=$((falhas + 1)); }
sleep 1
conferir "entrada fechada" "${P[@]}"

# 5. O resultado: entrega e sai.
"${E[@]}" "$BIN" --webview-captcha "$MORTO" > "$T/saida" 2>/dev/null < /dev/null &
H=$!
# Ela sai sozinha: os processos dela são anotados enquanto ela vive.
fim=$(( $(date +%s%3N) + 15000 ))
: > "$T/pids"
while kill -0 "$H" 2>/dev/null && [ "$(date +%s%3N)" -lt "$fim" ]; do anotar "$H" >> "$T/pids"; sleep 0.1; done
mapfile -t P < <(sort -u "$T/pids")
if ! kill -0 "$H" 2>/dev/null; then echo "ok: resultado: $(cat "$T/saida")"; else echo "FALHOU: resultado: não saiu"; falhas=$((falhas + 1)); kill -KILL -- "-$H"; fi
wait "$H" 2>/dev/null
sleep 1
conferir "resultado" "${P[@]}"

echo "falhas: $falhas"
[ "$falhas" -eq 0 ]
