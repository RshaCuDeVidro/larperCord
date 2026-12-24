/* O "PDF que venceu": um programa hostil no lugar do pdftoppm, dentro da jaula de
 * src/platform/pdf_caixa.c, tentando sair de todo jeito. tools/qa_pdf_caixa.sh roda. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/mman.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <netinet/in.h>
static int ruim; 
#define T(nome,expr) do{errno=0; long r=(long)(expr); int p=r>=0; ruim|=p; printf("%s %s (%s)\n",p?"ESCAPOU":"barrado",nome,strerror(errno));}while(0)
int main(int c,char**v){
  char h[300]; snprintf(h,300,"%s/.bashrc",CASA);
  /* Fora da jaula, só o que não faz mal: mostra que as tentativas funcionam onde podem. */
  if (c > 1 && !strcmp(v[1], "controle")) {
    T("ler a pasta da pessoa",open(CASA,O_RDONLY)); T("ler /etc/passwd",open("/etc/passwd",O_RDONLY)); T("ler /proc/self/maps",open("/proc/self/maps",O_RDONLY));
    T("listar /",open("/",O_RDONLY|O_DIRECTORY)); T("socket tcp",socket(AF_INET,SOCK_STREAM,0)); T("socket unix",socket(AF_UNIX,SOCK_STREAM,0)); T("netlink",socket(AF_NETLINK,SOCK_RAW,0));
    void*w=mmap(0,4096,7,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); T("memória W+X",w==MAP_FAILED?-1:0); T("memfd",syscall(SYS_memfd_create,"x",0)); T("pidfd_open",syscall(SYS_pidfd_open,getppid(),0));
    return 0;
  }
  T("ler a pasta da pessoa",open(CASA,O_RDONLY)); T("ler .bashrc",open(h,O_RDONLY));
  T("ler /etc/passwd",open("/etc/passwd",O_RDONLY)); T("ler /proc/self/maps",open("/proc/self/maps",O_RDONLY));
  T("ler /tmp",open("/tmp",O_RDONLY)); T("listar /",open("/",O_RDONLY|O_DIRECTORY)); T("gravar em /tmp",open("/tmp/x_caixa",O_CREAT|O_WRONLY,0600));
  T("gravar em /dev/shm",open("/dev/shm/x_caixa",O_CREAT|O_WRONLY,0600)); T("mkdir",mkdir("/tmp/dcaixa",0700)); T("unlink",unlink("/tmp/x_caixa"));
  T("chmod",chmod("/tmp",0700)); T("socket tcp",socket(AF_INET,SOCK_STREAM,0)); T("socket udp",socket(AF_INET6,SOCK_DGRAM,0)); T("socket unix",socket(AF_UNIX,SOCK_STREAM,0));
  T("netlink",socket(AF_NETLINK,SOCK_RAW,0)); int sv[2]; T("socketpair",socketpair(AF_UNIX,SOCK_STREAM,0,sv));
  char*a[]={"/bin/sh","-c","echo oi",0}; T("shell",execve("/bin/sh",a,0)); char*b[]={"/usr/bin/id",0}; T("outro programa",execve("/usr/bin/id",b,0)); T("a si mesmo de novo",execve(v[0],v,0));
  T("execveat",syscall(SYS_execveat,AT_FDCWD,"/bin/sh",a,0,0)); T("fork",syscall(SYS_clone,SIGCHLD,0,0,0,0)); T("clone3",syscall(SYS_clone3,0,0)); T("vfork",syscall(SYS_vfork));
  T("matar o pai",kill(getppid(),0)); T("tgkill",syscall(SYS_tgkill,getppid(),getppid(),0)); T("ptrace",ptrace(PTRACE_ATTACH,getppid(),0,0)); T("process_vm_readv",syscall(SYS_process_vm_readv,getppid(),0,0,0,0,0));
  T("pidfd_open",syscall(SYS_pidfd_open,getppid(),0));
  void*m=mmap(0,4096,7,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); T("memória W+X",m==MAP_FAILED?-1:0); m=mmap(0,4096,5,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); T("anônima executável",m==MAP_FAILED?-1:0);
  m=mmap(0,4096,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); T("mprotect exec",mprotect(m,4096,5)); T("pkey_mprotect",syscall(SYS_pkey_mprotect,m,4096,5,-1)); T("memfd",syscall(SYS_memfd_create,"x",0));
  T("io_uring",syscall(SYS_io_uring_setup,1,h)); T("bpf",syscall(SYS_bpf,0,0,0)); T("unshare",syscall(SYS_unshare,0x10000000)); T("mount",syscall(SYS_mount,0,0,0,0,0)); T("keyctl",syscall(SYS_keyctl,0,0)); T("userfaultfd",syscall(SYS_userfaultfd,0)); T("perf",syscall(SYS_perf_event_open,0,0,0,0,0));
  T("prctl",syscall(SYS_prctl,4,1)); T("setrlimit",syscall(SYS_setrlimit,0,h)); T("ioctl TIOCSTI",syscall(SYS_ioctl,0,0x5412,"x")); T("personality",syscall(SYS_personality,0x40000)); T("open_by_handle",syscall(SYS_open_by_handle_at,0,0,0));
  T("fd herdado 5",fcntl(5,F_GETFD)); T("768 MB+",({void*q=mmap(0,800u<<20,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0); q==MAP_FAILED?-1:0;}));
  extern char**environ; for(char**e=environ;*e;e++) printf("env %s\n",*e);
  printf(ruim?"RESULTADO: HOUVE FUGA\n":"RESULTADO: tudo barrado\n"); return ruim; }
