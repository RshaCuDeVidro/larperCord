/* A jaula em que um PDF de alguém é aberto (Linux). O larperCord nunca interpreta PDF no
 * próprio processo: ele se executa de novo com --pdf-caixa (src/main.zig), e aqui, antes de
 * olhar um byte do arquivo, o filho perde tudo o que não é preciso e vira o pdftoppm,
 * o pdfinfo ou o pdftotext do sistema (poppler). Um PDF que explore uma falha deles cai num processo que:
 *   - não lê a pasta da pessoa, nem /proc, nem /tmp: só as bibliotecas e as fontes do sistema;
 *   - não grava, não cria nem apaga arquivo nenhum;
 *   - não abre socket nenhum (nem rede, nem D-Bus, nem o da área de trabalho);
 *   - não executa outro programa (nem um shell), não cria processo nem thread;
 *   - não toca em outro processo (sinal, ptrace, memória);
 *   - não ganha memória que se escreve e se executa;
 *   - tem teto de memória, de CPU e de arquivos abertos, e morre com o larperCord.
 * O PDF chega já aberto na entrada, e o que sai são pixels crus, conferidos em
 * src/core/ppm.zig. Falhou qualquer passo (kernel sem Landlock ou seccomp): sai com 125 sem
 * abrir o PDF, e a interface diz por quê. Nunca segue sem a jaula. */
#ifdef __linux__
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <unistd.h>

#define SEM_JAULA 125
#define SEM_PROGRAMA 124

/* As estruturas do Landlock, daqui: o cabeçalho do sistema de quem compila pode ser antigo. */
struct ll_regras { uint64_t fs, rede, escopo; };
struct __attribute__((packed)) ll_pasta { uint64_t pode; int32_t fd; };
#ifndef __NR_landlock_create_ruleset
#define __NR_landlock_create_ruleset 444
#define __NR_landlock_add_rule 445
#define __NR_landlock_restrict_self 446
#endif
#ifndef __NR_close_range
#define __NR_close_range 436
#endif
#define LL_EXECUTA (1ull << 0)
#define LL_LE (1ull << 2)
#define LL_LISTA (1ull << 3)

static int deixa(int regras, const char *caminho, uint64_t pode) {
    struct ll_pasta p = {pode, open(caminho, O_PATH | O_CLOEXEC)};
    if (p.fd < 0) return 0; /* Não existe neste sistema: não há o que liberar. */
    long r = syscall(__NR_landlock_add_rule, regras, 1, &p, 0);
    close(p.fd);
    return r == 0 ? 0 : -1;
}

static int arquivos(const char *programa) {
    long abi = syscall(__NR_landlock_create_ruleset, NULL, 0, 1);
    if (abi < 1) return -1;
    struct ll_regras r = {0, 0, 0};
    /* Tudo o que esta versão do Landlock sabe negar é negado, menos o que `deixa` libera. */
    r.fs = (1ull << 13) - 1;
    if (abi >= 2) r.fs |= 1ull << 13; /* mudar de pasta */
    if (abi >= 3) r.fs |= 1ull << 14; /* truncar */
    if (abi >= 5) r.fs |= 1ull << 15; /* ioctl de dispositivo */
    if (abi >= 4) r.rede = 3;         /* TCP: escutar e conectar */
    if (abi >= 6) r.escopo = 3;       /* sockets abstratos e sinais para fora */
    size_t tam = abi >= 6 ? 24 : abi >= 4 ? 16 : 8;
    int fd = (int)syscall(__NR_landlock_create_ruleset, &r, tam, 0);
    if (fd < 0) return -1;
    static const char *const ler[] = {
        "/usr/lib", "/usr/lib64", "/lib", "/lib64", "/usr/local/lib", "/etc/ld.so.cache",
        "/etc/fonts", "/usr/share/fonts", "/usr/local/share/fonts", "/usr/share/fontconfig",
        "/usr/share/poppler", "/usr/share/ghostscript", "/usr/share/X11/fonts", "/var/cache/fontconfig",
        "/usr/lib/locale", "/usr/share/locale",
    };
    /* Só o carregador de bibliotecas e o próprio programa podem ser executados. */
    static const char *const carregador[] = {
        "/lib64/ld-linux-x86-64.so.2", "/lib/ld-linux-aarch64.so.1", "/lib/ld-musl-x86_64.so.1", "/lib/ld-musl-aarch64.so.1",
    };
    int mal = 0;
    for (size_t i = 0; i < sizeof ler / sizeof *ler; i++) {
        /* Um arquivo solto não aceita o direito de listar. */
        if (deixa(fd, ler[i], LL_LE | LL_LISTA) != 0 && deixa(fd, ler[i], LL_LE) != 0) mal = 1;
    }
    for (size_t i = 0; i < sizeof carregador / sizeof *carregador; i++) mal |= deixa(fd, carregador[i], LL_LE | LL_EXECUTA) != 0;
    mal |= deixa(fd, programa, LL_LE | LL_EXECUTA) != 0;
    if (!mal && syscall(__NR_landlock_restrict_self, fd, 0) != 0) mal = 1;
    close(fd);
    return mal ? -1 : 0;
}

#if defined(__x86_64__)
#define ARQUITETURA AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define ARQUITETURA AUDIT_ARCH_AARCH64
#endif

#define CARREGA(campo) BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, campo))
#define ARG(n, metade) BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args) + 8 * (n) + 4 * (metade))
#define DEVOLVE(x) BPF_STMT(BPF_RET | BPF_K, (x))
#define NEGA(e) DEVOLVE(SECCOMP_RET_ERRNO | (e))
#define LIBERA DEVOLVE(SECCOMP_RET_ALLOW)
/* Uma chamada liberada inteira. */
#define SIM(nome) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_##nome, 0, 1), LIBERA

static int chamadas(const char *programa) {
#ifndef ARQUITETURA
    (void)programa;
    return -1;
#else
    uint64_t fim = (uint64_t)(uintptr_t)programa;
    struct sock_filter f[] = {
        CARREGA(arch),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, ARQUITETURA, 1, 0),
        DEVOLVE(SECCOMP_RET_KILL_PROCESS),
        CARREGA(nr),
#if defined(__x86_64__)
        /* As chamadas x32 têm outros números. */
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 0x40000000u, 0, 1),
        DEVOLVE(SECCOMP_RET_KILL_PROCESS),
#endif
        /* execve só com o nome que está neste endereço: o do programa, uma vez (o endereço
         * deixa de existir com o processo novo). */
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_execve, 0, 6),
        ARG(0, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, (uint32_t)fim, 0, 3),
        ARG(0, 1),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, (uint32_t)(fim >> 32), 0, 1),
        LIBERA,
        NEGA(EPERM),
        /* Memória executável: só a de um arquivo (as bibliotecas), e nunca com escrita. */
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_mmap, 0, 7),
        ARG(2, 0),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 4, 0, 4),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 2, 2, 0),
        ARG(3, 0),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 0x20, 0, 1),
        NEGA(EPERM),
        LIBERA,
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_mprotect, 0, 4),
        ARG(2, 0),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 4, 0, 1),
        NEGA(EPERM),
        LIBERA,
        /* prlimit64 só de si mesmo. */
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_prlimit64, 0, 4),
        ARG(0, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0, 0, 1),
        LIBERA,
        NEGA(EPERM),
        SIM(read), SIM(readv), SIM(pread64), SIM(write), SIM(writev), SIM(lseek), SIM(close),
        SIM(openat), SIM(fstat), SIM(statx), SIM(getdents64), SIM(readlinkat), SIM(faccessat),
        SIM(fcntl), SIM(fstatfs), SIM(statfs), SIM(getcwd), SIM(fadvise64), SIM(dup),
        SIM(munmap), SIM(mremap), SIM(madvise), SIM(brk),
        SIM(futex), SIM(set_tid_address), SIM(set_robust_list), SIM(getrandom), SIM(sched_yield),
        SIM(rt_sigaction), SIM(rt_sigprocmask), SIM(rt_sigreturn), SIM(sigaltstack),
        SIM(clock_gettime), SIM(clock_getres), SIM(clock_nanosleep), SIM(gettimeofday), SIM(times), SIM(getrusage),
        SIM(getpid), SIM(gettid), SIM(getuid), SIM(geteuid), SIM(getgid), SIM(getegid),
        SIM(uname), SIM(sysinfo), SIM(sched_getaffinity), SIM(exit), SIM(exit_group),
#ifdef __NR_newfstatat
        SIM(newfstatat),
#endif
#ifdef __NR_faccessat2
        SIM(faccessat2),
#endif
#ifdef __NR_rseq
        SIM(rseq),
#endif
#if defined(__x86_64__)
        SIM(open), SIM(stat), SIM(lstat), SIM(access), SIM(readlink), SIM(arch_prctl), SIM(time),
#endif
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_ioctl, 0, 1),
        NEGA(ENOTTY),
        /* O resto (socket, clone, kill, ptrace, io_uring, bpf, mount, memfd…) não existe aqui. */
        NEGA(EPERM),
    };
    struct sock_fprog p = {(unsigned short)(sizeof f / sizeof *f), f};
    return prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &p, 0, 0);
#endif
}

static int teto(int qual, rlim_t n) {
    struct rlimit r = {n, n};
    return setrlimit(qual, &r);
}

/* Fecha a jaula e vira `programa` (caminho absoluto, um dos nossos). Só volta para sair. */
void larper_pdf_caixa(const char *programa, char *const argv[]) {
    static char *const ambiente[] = {"LC_ALL=C.UTF-8", "HOME=/nao-existe", "MALLOC_ARENA_MAX=1", NULL};
    if (access(programa, X_OK) != 0) _exit(SEM_PROGRAMA);
    int nada = open("/dev/null", O_WRONLY);
    if (nada < 0 || dup2(nada, 2) < 0) _exit(SEM_JAULA);
    if (chdir("/") != 0) _exit(SEM_JAULA);
    if (syscall(__NR_close_range, 3u, ~0u, 0) != 0) _exit(SEM_JAULA);
    if (prctl(PR_SET_PDEATHSIG, SIGKILL) != 0 || getppid() == 1) _exit(SEM_JAULA);
    if (teto(RLIMIT_AS, 768u << 20) || teto(RLIMIT_CPU, 10) || teto(RLIMIT_FSIZE, 0) || teto(RLIMIT_NOFILE, 64) || teto(RLIMIT_CORE, 0) || teto(RLIMIT_NPROC, 0)) _exit(SEM_JAULA);
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) _exit(SEM_JAULA);
    if (arquivos(programa) != 0 || chamadas(programa) != 0) _exit(SEM_JAULA);
    execve(programa, argv, ambiente);
    _exit(SEM_JAULA);
}
#endif
