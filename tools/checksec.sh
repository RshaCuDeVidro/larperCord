#!/usr/bin/env bash
# Confere o endurecimento do executável de Linux (o das releases sai do linux-portable.yml,
# que roda isto depois de compilar). Falha se algum destes voltar atrás:
#   PIE         ELF do tipo DYN com a marca PIE (o ASLR move o próprio executável);
#   RELRO       GNU_RELRO e BIND_NOW (a tabela de funções importadas fica só leitura);
#   NX          GNU_STACK sem execução;
#   RUNPATH     nenhum RPATH/RUNPATH (as bibliotecas vêm de onde o sistema diz);
#   stack       o canário do stack protector no código (o C, build.zig e linux_deps.sh);
#   fortify     alguma __*_chk da libc (o _FORTIFY_SOURCE=2).
# As strings com o caminho da pasta do build só aparecem no relatório.
#   tools/checksec.sh zig-out/bin/larpercord
set -uo pipefail
bin="${1:?uso: tools/checksec.sh <executável>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
ok() { printf '  ok      %s\n' "$1"; }
bad() { printf '  FALHOU  %s\n' "$1"; fail=1; }

hdr="$(readelf -hW "$bin" 2>/dev/null)" || { echo "não é um ELF: $bin"; exit 1; }
dyn="$(readelf -dW "$bin")"
ph="$(readelf -lW "$bin")"
syms="$(readelf --dyn-syms -W "$bin")"
echo "checksec: $bin"

if grep -qE 'Type:[[:space:]]+DYN' <<<"$hdr" && grep -qE '\(FLAGS_1\).*PIE' <<<"$dyn"; then ok "PIE"; else bad "PIE (o ELF tem que ser DYN com FLAGS_1 PIE)"; fi
if grep -q 'GNU_RELRO' <<<"$ph"; then ok "RELRO"; else bad "RELRO (sem GNU_RELRO)"; fi
if grep -qE '\(FLAGS\).*BIND_NOW|\(FLAGS_1\).*NOW' <<<"$dyn"; then ok "BIND_NOW (RELRO inteiro)"; else bad "BIND_NOW (sem ele o RELRO é parcial)"; fi
stack="$(awk '$1 == "GNU_STACK" { print $7 }' <<<"$ph")"
if [ "$stack" = "RW" ]; then ok "NX (pilha $stack)"; else bad "NX (GNU_STACK: '${stack:-ausente}')"; fi
if grep -qE '\((RPATH|RUNPATH)\)' <<<"$dyn"; then bad "RUNPATH: $(grep -E '\((RPATH|RUNPATH)\)' <<<"$dyn" | sed 's/.*\[\(.*\)\]/\1/')"; else ok "sem RPATH/RUNPATH"; fi
# O __stack_chk_fail pode vir da libc (tabela dinâmica) ou do compiler_rt do Zig (local, e
# some com o strip): conta as funções que leem o canário (%fs:0x28 no x86-64).
canario="$(objdump -d --no-show-raw-insn "$bin" 2>/dev/null | grep -c '%fs:0x28' || true)"
if grep -q '__stack_chk_fail' <<<"$syms" || [ "${canario:-0}" -gt 0 ]; then ok "stack protector ($canario leituras do canário)"; else bad "stack protector (nenhum __stack_chk_fail nem canário)"; fi
chk="$(grep -oE ' __[a-z0-9_]+_chk(@|$)' <<<"$syms" | sort -u | wc -l)"
if [ "$chk" -gt 0 ]; then ok "fortify ($chk funções __*_chk)"; else bad "fortify (nenhuma __*_chk)"; fi

paths="$(strings -a "$bin" | grep -cF "$root" || true)"
echo "  info    strings com $root: $paths"
exit "$fail"
