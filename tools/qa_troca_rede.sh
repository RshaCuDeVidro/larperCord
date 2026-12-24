#!/usr/bin/env bash
# A VPN que liga, troca e desliga com o app aberto (src/net/rede_mudou.zig): o app tem de largar
# a conexão da rede de antes e voltar em segundos, com RESUME. O executável do QA fica no
# Discord de mentira (a bateria da conta grande, que dura minutos) numa rede só dele (unshare
# --net), com placas de mentira; o servidor responde o tempo todo pelo 127.0.0.1, então só a
# vigia da rede explica uma reconexão. Nada sai da máquina.
#   tools/qa_troca_rede.sh [executável]   (padrão: .zig-cache/qa/bin/larpercord, com -Dqa=true)
set -uo pipefail
cd "$(dirname "$0")/.."
bin="${1:-./.zig-cache/qa/bin/larpercord}"
[ -x "$bin" ] || { echo "troca de rede: falta o executável ($bin)"; exit 1; }
if [ -z "${TROCA_DENTRO:-}" ]; then
    exec env TROCA_DENTRO=1 unshare --map-current-user --keep-caps --net -- "$0" "$@"
fi
if ip route 2>/dev/null | grep -q default; then echo "troca de rede: a rede não ficou isolada"; exit 1; fi
ip link set lo up || exit 1
ip link add casa type dummy && ip addr add 10.9.0.2/24 dev casa && ip link set casa up && ip route add default via 10.9.0.1 metric 100 || exit 1

out="$PWD/qa-out/troca-rede"
rm -rf "$out" && mkdir -p "$out"/{home,config,cache,data,state,run,tmp} && chmod 700 "$out/run"
coproc SRV { exec python3 -I tools/discord_falso.py --conta grande; }
srv_pid=$SRV_PID
app_pid=""
trap 'kill $srv_pid $app_pid 2>/dev/null' EXIT
port=""
read -r -t 20 port <&"${SRV[0]}" || true
[[ "$port" =~ ^[0-9]+$ ]] || { echo "troca de rede: o Discord de mentira não subiu"; exit 1; }
env -u WAYLAND_DISPLAY -u DISPLAY -u DBUS_SESSION_BUS_ADDRESS SDL_VIDEO_DRIVER=offscreen \
    HOME="$out/home" XDG_CONFIG_HOME="$out/config" XDG_CACHE_HOME="$out/cache" XDG_DATA_HOME="$out/data" \
    XDG_STATE_HOME="$out/state" XDG_RUNTIME_DIR="$out/run" TMPDIR="$out/tmp" \
    QA_SUITE=conta-grande LARPER_QA_DISCORD="http://127.0.0.1:$port" LARPER_TOKEN=larper-qa-token-falso-nao-e-do-discord \
    LARPER_RENDERER="${LARPER_RENDERER:-opengl}" timeout 120 "$bin" --qa --theme classico > "$out/app.log" 2>&1 &
app_pid=$!
python3 -I - "http://127.0.0.1:$port" <<'EOF'
import json, subprocess, sys, time, urllib.request
def estado():
    with urllib.request.urlopen(sys.argv[1] + "/ctl/state", timeout=5) as r:
        return json.load(r)["conns"]
def ip(*a):
    subprocess.run(["ip", *a], check=True)
def espera(f, s):
    t0 = time.monotonic()
    while time.monotonic() - t0 < s:
        if f(estado()):
            return time.monotonic() - t0
        time.sleep(0.1)
    return None
def aberta(cs):
    return bool(cs) and (cs[-1]["resumed"] or cs[-1]["hb"]) and cs[-1]["closed"] is None
falhas = 0
def confere(nome, ok, extra=""):
    global falhas
    falhas += not ok
    print(("ok    " if ok else "FALHA ") + nome + (f" ({extra})" if extra else ""), flush=True)
if espera(aberta, 60) is None:
    print("troca de rede: o app não conectou"); sys.exit(1)
time.sleep(5)
n = len(estado())
time.sleep(5)
confere("com a rede parada, nada de reconectar", len(estado()) == n)
def liga(nome, fim):
    ip("link", "add", nome, "type", "dummy"); ip("addr", "add", f"10.{fim}.0.2/24", "dev", nome)
    ip("link", "set", nome, "up"); ip("route", "add", "default", "via", f"10.{fim}.0.1", "metric", "50")
def troca(nome, f):
    n = len(estado())
    f()
    s = espera(lambda cs: len(cs) > n and aberta(cs), 12)
    novas = estado()[n:]
    confere(nome, s is not None and novas[0]["resumed"], f"voltou em {s:.1f} s" if s is not None else "não voltou")
    time.sleep(3)
    confere("  e fica de pé", len(estado()) == n + 1, f"{len(estado()) - n} conexões")
troca("a VPN ligou", lambda: liga("vpn1", 7))
def outra():
    ip("link", "del", "vpn1"); liga("vpn2", 8)
troca("trocou de VPN", outra)
troca("a VPN desligou", lambda: ip("link", "del", "vpn2"))
sys.exit(1 if falhas else 0)
EOF
rc=$?
[ "$rc" = 0 ] && echo "troca de rede: tudo passou" || { echo "troca de rede: houve falhas"; tail -n 15 "$out/app.log"; }
exit "$rc"
