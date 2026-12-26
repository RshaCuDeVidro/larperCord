#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <aclapi.h>
#include <userenv.h>
#include <sddl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef HRESULT(WINAPI *f_perfil)(PCWSTR, PCWSTR, PCWSTR, PSID_AND_ATTRIBUTES, DWORD, PSID *);
typedef HRESULT(WINAPI *f_deriva)(PCWSTR, PSID *);
typedef HRESULT(WINAPI *f_pasta)(PCWSTR, PWSTR *);
typedef BOOL(WINAPI *f_sidtxt)(PSID, LPWSTR *);
typedef void(WINAPI *f_cofree)(void *);

static int isolado(HANDLE processo) {
    HANDLE t;
    DWORD ac = 0, n = 0;
    BOOL job = FALSE;
    if (!OpenProcessToken(processo, TOKEN_QUERY, &t)) return 0;
    BOOL ok = GetTokenInformation(t, TokenIsAppContainer, &ac, sizeof ac, &n);
    CloseHandle(t);
    return ok && ac && IsProcessInJob(processo, NULL, &job) && job;
}

static int libera_exe(wchar_t *exe, PSID sid) {
    PACL velha = NULL, nova = NULL;
    PSECURITY_DESCRIPTOR sd = NULL;
    int ok = 0;
    DWORD rc = GetNamedSecurityInfoW(exe, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, &velha, NULL, &sd);
    if (rc != ERROR_SUCCESS) { printf("    libera GetNamedSecurityInfo rc=%lu\n", rc); return 0; }
    EXPLICIT_ACCESSW ea = {.grfAccessPermissions = FILE_GENERIC_READ | FILE_GENERIC_EXECUTE, .grfAccessMode = GRANT_ACCESS, .grfInheritance = NO_INHERITANCE};
    ea.Trustee.TrusteeForm = TRUSTEE_IS_SID;
    ea.Trustee.TrusteeType = TRUSTEE_IS_UNKNOWN;
    ea.Trustee.ptstrName = (LPWSTR)sid;
    rc = SetEntriesInAclW(1, &ea, velha, &nova);
    if (rc != ERROR_SUCCESS) printf("    libera SetEntriesInAcl rc=%lu\n", rc);
    else {
        rc = SetNamedSecurityInfoW(exe, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION, NULL, NULL, nova, NULL);
        if (rc != ERROR_SUCCESS) printf("    libera SetNamedSecurityInfo rc=%lu\n", rc);
        ok = rc == ERROR_SUCCESS;
    }
    if (nova) LocalFree(nova);
    LocalFree(sd);
    return ok;
}

static void mostra_token(void) {
    HANDLE t;
    DWORD v = 0, n = 0;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &t)) {
        GetTokenInformation(t, TokenElevation, &v, sizeof v, &n);
        printf("parent elevated=%lu", v);
        v = 0;
        GetTokenInformation(t, TokenIsAppContainer, &v, sizeof v, &n);
        printf(" appcontainer=%lu\n", v);
        CloseHandle(t);
    }
}

static int filho_modo(const wchar_t *modo) {
    if (wcscmp(modo, L"--child0") == 0) return 0;
    if (wcscmp(modo, L"--child1") == 0) {
        HANDLE t;
        DWORD ac = 0, n = 0;
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &t)) return 11;
        BOOL ok = GetTokenInformation(t, TokenIsAppContainer, &ac, sizeof ac, &n);
        CloseHandle(t);
        if (!ok || !ac) return 12;
        BOOL job = FALSE;
        if (!IsProcessInJob(GetCurrentProcess(), NULL, &job) || !job) return 13;
        return 0;
    }
    if (wcscmp(modo, L"--child2") == 0) {
        char out[64];
        int n = snprintf(out, sizeof out, "abc %d", 7);
        return n == 5 ? 0 : 21;
    }
    if (wcscmp(modo, L"--child3") == 0) {
        DWORD foi = 0;
        return WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), "HELLO\n", 6, &foi, NULL) && foi == 6 ? 0 : 31;
    }
    if (wcscmp(modo, L"--child") == 0) {
        HANDLE t;
        DWORD ac = 0, n = 0, el = 0;
        OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &t);
        GetTokenInformation(t, TokenIsAppContainer, &ac, sizeof ac, &n);
        GetTokenInformation(t, TokenElevation, &el, sizeof el, &n);
        CloseHandle(t);
        char out[128];
        int len = snprintf(out, sizeof out, "CHILD ac=%lu el=%lu job=%d\n", ac, el, (int)IsProcessInJob(GetCurrentProcess(), NULL, NULL));
        DWORD foi = 0;
        WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), out, (DWORD)len, &foi, NULL);
        return 0;
    }
    return 99;
}

int wmain(int argc, wchar_t **argv) {
    if (argc > 1 && wcsncmp(argv[1], L"--child", 7) == 0) return filho_modo(argv[1]);
    mostra_token();
    HMODULE ue = LoadLibraryExW(L"userenv.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE adv = LoadLibraryExW(L"advapi32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    HMODULE ole = LoadLibraryExW(L"ole32.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    f_perfil perfil = (f_perfil)(void *)GetProcAddress(ue, "CreateAppContainerProfile");
    f_deriva deriva = (f_deriva)(void *)GetProcAddress(ue, "DeriveAppContainerSidFromAppContainerName");
    f_pasta pasta = (f_pasta)(void *)GetProcAddress(ue, "GetAppContainerFolderPath");
    f_sidtxt sidtxt = (f_sidtxt)(void *)GetProcAddress(adv, "ConvertSidToStringSidW");
    f_cofree cofree = (f_cofree)(void *)GetProcAddress(ole, "CoTaskMemFree");
    static const wchar_t nome[] = L"larperCord.pdf";
    PSID sid = NULL;
    HRESULT hr = perfil(nome, L"larperCord PDF", L"larperCord PDF", NULL, 0, &sid);
    if (FAILED(hr)) { hr = deriva(nome, &sid); if (FAILED(hr)) { printf("sid hr=0x%08lx\n", (unsigned long)hr); return 1; } }
    LPWSTR sid_txt = NULL;
    sidtxt(sid, &sid_txt);
    PWSTR pasta_dir = NULL;
    hr = pasta(sid_txt, &pasta_dir);
    printf("pasta=%ls\n", pasta_dir ? pasta_dir : L"(null)");
    LocalFree(sid_txt);
    if (!pasta_dir) return 1;
    wchar_t exe[1024], sys[300], local[1024], cmd[2300], env[4096];
    GetModuleFileNameW(NULL, exe, 1024);
    GetSystemWindowsDirectoryW(sys, 260);
    GetEnvironmentVariableW(L"LOCALAPPDATA", local, 1024);
    const wchar_t *modos[] = {L"--child0", L"--child1", L"--child2", L"--child3", L"--child"};
    const wchar_t *nomes[] = {L"child0 retorno", L"child1 token+job", L"child2 snprintf", L"child3 WriteFile", L"child token+snprintf+write"};
    for (int cp = 0; cp < 2; cp++) {
        for (int mi = 0; mi < 5; mi++) {
            printf("\n=== %ls childpol=%d ===\n", nomes[mi], cp);
            wchar_t copia[1200];
            swprintf(copia, 1200, L"%ls\\probe-pdf-%lu-%lu.exe", pasta_dir, (unsigned long)GetCurrentProcessId(), (unsigned long)GetCurrentThreadId());
            if (!CopyFileW(exe, copia, FALSE)) { printf("copy fail %lu\n", GetLastError()); continue; }
            libera_exe(copia, sid);
            swprintf(cmd, 2300, L"\"%ls\" %ls", copia, modos[mi]);
            int p = 0;
            p += swprintf(env + p, 4096 - p, L"LOCALAPPDATA=%ls", local) + 1;
            p += swprintf(env + p, 4096 - p, L"PATH=%ls\\System32", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"SystemRoot=%ls", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"windir=%ls", sys) + 1;
            env[p] = 0;
            SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
            HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
            CreatePipe(&in_r, &in_w, &sa, 65536);
            CreatePipe(&out_r, &out_w, &sa, 65536);
            SetHandleInformation(in_w, HANDLE_FLAG_INHERIT, 0);
            SetHandleInformation(out_r, HANDLE_FLAG_INHERIT, 0);
            HANDLE job = CreateJobObjectW(NULL, NULL);
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION li = {0};
            li.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS | JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_PROCESS_TIME | JOB_OBJECT_LIMIT_DIE_ON_UNHANDLED_EXCEPTION;
            li.BasicLimitInformation.ActiveProcessLimit = 1;
            li.BasicLimitInformation.PerProcessUserTimeLimit.QuadPart = 10LL * 10000000;
            li.ProcessMemoryLimit = (SIZE_T)1024 << 20;
            JOBOBJECT_BASIC_UI_RESTRICTIONS ui = {JOB_OBJECT_UILIMIT_HANDLES | JOB_OBJECT_UILIMIT_READCLIPBOARD | JOB_OBJECT_UILIMIT_WRITECLIPBOARD | JOB_OBJECT_UILIMIT_SYSTEMPARAMETERS | JOB_OBJECT_UILIMIT_DISPLAYSETTINGS | JOB_OBJECT_UILIMIT_GLOBALATOMS | JOB_OBJECT_UILIMIT_DESKTOP | JOB_OBJECT_UILIMIT_EXITWINDOWS};
            SetInformationJobObject(job, JobObjectExtendedLimitInformation, &li, sizeof li);
            SetInformationJobObject(job, JobObjectBasicUIRestrictions, &ui, sizeof ui);
            SIZE_T tam = 0;
            int nattrs = 1 + (cp ? 1 : 0);
            InitializeProcThreadAttributeList(NULL, nattrs, 0, &tam);
            LPPROC_THREAD_ATTRIBUTE_LIST at = malloc(tam);
            InitializeProcThreadAttributeList(at, nattrs, 0, &tam);
            SECURITY_CAPABILITIES caps = {.AppContainerSid = sid};
            HANDLE herda[2] = {in_r, out_w};
            DWORD sem_filhos = 1;
            UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES, &caps, sizeof caps, NULL, NULL);
            if (cp) UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, herda, sizeof herda, NULL, NULL);
            if (cp) UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_CHILD_PROCESS_POLICY, &sem_filhos, sizeof sem_filhos, NULL, NULL);
            STARTUPINFOEXW si = {0};
            si.StartupInfo.cb = sizeof si;
            si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
            si.StartupInfo.hStdInput = in_r;
            si.StartupInfo.hStdOutput = out_w;
            si.lpAttributeList = at;
            PROCESS_INFORMATION pi = {0};
            BOOL abriu = CreateProcessW(copia, cmd, NULL, NULL, TRUE, CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT, env, sys, &si.StartupInfo, &pi);
            printf("CreateProcess=%d err=%lu", abriu, GetLastError());
            if (abriu) {
                BOOL ass = AssignProcessToJobObject(job, pi.hProcess);
                printf(" assign=%d err=%lu isolado=%d", ass, GetLastError(), isolado(pi.hProcess));
                CloseHandle(in_r); in_r = NULL;
                CloseHandle(out_w); out_w = NULL;
                ResumeThread(pi.hThread);
                char out[4096]; DWORD total = 0;
                for (;;) {
                    DWORD tem = 0, li2 = 0;
                    if (!PeekNamedPipe(out_r, NULL, 0, NULL, &tem, NULL)) break;
                    if (tem == 0) { if (WaitForSingleObject(pi.hProcess, 0) == WAIT_OBJECT_0) break; Sleep(5); continue; }
                    if (!ReadFile(out_r, out + total, tem > sizeof out - 1 - total ? sizeof out - 1 - total : tem, &li2, NULL)) break;
                    total += li2;
                    if (total >= sizeof out - 1) break;
                }
                out[total] = 0;
                WaitForSingleObject(pi.hProcess, 3000);
                DWORD cod = 0; GetExitCodeProcess(pi.hProcess, &cod);
                printf(" exit=0x%08lx out=[%s]", cod, out);
                TerminateProcess(pi.hProcess, 1);
                CloseHandle(pi.hProcess);
                CloseHandle(pi.hThread);
            }
            printf("\n");
            CloseHandle(job);
            if (in_r) CloseHandle(in_r);
            if (in_w) CloseHandle(in_w);
            if (out_r) CloseHandle(out_r);
            if (out_w) CloseHandle(out_w);
            DeleteProcThreadAttributeList(at);
            free(at);
            DeleteFileW(copia);
        }
    }
    cofree(pasta_dir);
    FreeSid(sid);
    return 0;
}
