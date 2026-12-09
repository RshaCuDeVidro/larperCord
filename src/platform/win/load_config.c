/* Windows, só o .exe único (build.zig): a tabela de configuração de carga do executável
 * (IMAGE_LOAD_CONFIG_DIRECTORY, a que o ligador aponta pelo símbolo _load_config_used), com
 * um campo só preenchido: DependentLoadFlags = LOAD_LIBRARY_SEARCH_SYSTEM32. É ele que o
 * carregador do Windows usa para achar as DLLs que o .exe importa direto (version.dll,
 * winmm.dll, dinput8.dll, iphlpapi.dll, bcrypt.dll, crypt32.dll... as que não estão nas
 * KnownDLLs), antes de o `main` rodar: só da System32, nunca uma com o mesmo nome deixada
 * na pasta do programa ou na de onde ele foi aberto (a proteção do `main`,
 * platform/dll_pasta.zig, só vale para o que carrega depois). Com o ld do MinGW seria a
 * opção /DEPENDENTLOADFLAG do link.exe; o lld e o MinGW não têm, mas os dois usam esta
 * tabela se o símbolo existir. O build com as DLLs ao lado (o padrão de quem compila) não
 * leva isto: lá o SDL3.dll e companhia vêm justamente da pasta do programa. */
#include <windows.h>

__attribute__((used)) const IMAGE_LOAD_CONFIG_DIRECTORY64 _load_config_used = {
    .Size = sizeof(IMAGE_LOAD_CONFIG_DIRECTORY64),
    .DependentLoadFlags = LOAD_LIBRARY_SEARCH_SYSTEM32,
};
