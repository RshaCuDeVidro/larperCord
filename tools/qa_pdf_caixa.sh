#!/usr/bin/env bash
# A jaula do PDF (src/platform/pdf_caixa.c): um programa hostil dentro dela tenta ler arquivos,
# gravar, abrir rede, executar outro programa, mexer em outro processo e criar memória
# executável; nada pode passar. Depois, PDFs de verdade e PDFs feitos para travar.
set -u
cd "$(dirname "$0")/.."
raiz=$PWD
t=$(mktemp -d "${TMPDIR:-$raiz/.zig-cache}/pdf-caixa.XXXXXX")
trap 'rm -rf "$t"' EXIT
mal=0
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FALHOU $1: esperava $3, veio $2"; mal=1; fi; }
gcc -Wall -O2 -o "$t/roda" tools/pdf_caixa/roda.c && gcc -w -O2 -DCASA="\"$HOME\"" -o "$t/ataque" tools/pdf_caixa/ataque.c || exit 1
# Fora da jaula essas dez passam: senão o teste não provaria nada.
fora=$("$t/ataque" controle </dev/null 2>/dev/null | grep -c ESCAPOU)
[ "$fora" -ge 10 ] || { echo "FALHOU o ataque nem fora da jaula funciona ($fora)"; mal=1; }
saida=$( (exec 5</etc/passwd; LARPER_TOKEN=segredo "$t/roda" "$t/ataque" </dev/null) | cat)
echo "$saida" | grep ESCAPOU && mal=1
ok "nenhuma fuga ($(echo "$saida" | grep -c barrado) tentativas; fora da jaula, $fora passam)" "$(echo "$saida" | tail -1)" "RESULTADO: tudo barrado"
ok "o ambiente não chega lá" "$(echo "$saida" | grep -c segredo)" 0
if command -v pdftoppm >/dev/null; then
    (cd "$t" && python3 -I "$raiz/tools/pdf_caixa/gera.py")
    pp() { "$t/roda" /usr/bin/pdftoppm -f 1 -l 1 -scale-to 1800 - <"$t/$1.pdf" 2>/dev/null; }
    for f in bom js mil gigante; do ok "$f.pdf abre" "$(pp $f | head -c 3)" "P6"; done
    pdftoppm -f 1 -l 1 -scale-to 1800 - <"$t/bom.pdf" >"$t/fora.ppm"
    ok "e sai igual ao de fora" "$(pp bom | cmp - "$t/fora.ppm" && echo igual)" igual
    # O texto da página (escolher e copiar) sai pela mesma jaula.
    tx() { timeout 30 "$t/roda" /usr/bin/pdftotext -bbox-layout -enc UTF-8 -f 1 -l 1 - - <"$1" 2>/dev/null; }
    for f in bom js mil gigante; do ok "$f.pdf: o texto sai" "$(tx "$t/$f.pdf" | grep -c '<word.*Pagina')" 1; done
    pdftotext -bbox-layout -enc UTF-8 -f 1 -l 1 - - <src/qa_arquivos/texto.pdf >"$t/fora.txt"
    ok "e é igual ao de fora" "$(tx src/qa_arquivos/texto.pdf | cmp - "$t/fora.txt" && echo igual)" igual
    ini=$SECONDS
    ok "laco.pdf para sozinho, sem imagem" "$(pp laco | wc -c)" 0
    [ $((SECONDS - ini)) -le 20 ] || { echo "FALHOU laco.pdf levou $((SECONDS - ini)) s"; mal=1; }
fi
[ $mal = 0 ] && echo "jaula do pdf: tudo passou"
exit $mal
