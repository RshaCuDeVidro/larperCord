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

int wmain(int argc, wchar_t **argv) {
    if (argc > 1 && wcscmp(argv[1], L"--child0") == 0) return 0;
    if (argc > 1 && wcscmp(argv[1], L"--child") == 0) {
        HANDLE t;
        DWORD ac = 0, n = 0, el = 0;
        if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &t)) {
            GetTokenInformation(t, TokenIsAppContainer, &ac, sizeof ac, &n);
            GetTokenInformation(t, TokenElevation, &el, sizeof el, &n);
            CloseHandle(t);
        }
        char out[128];
        int len = snprintf(out, sizeof out, "CHILD ac=%lu el=%lu job=%d\n", ac, el, (int)IsProcessInJob(GetCurrentProcess(), NULL, NULL));
        DWORD foi = 0;
        WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), out, (DWORD)len, &foi, NULL);
        return 0;
    }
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
    if (FAILED(hr)) {
        hr = deriva(nome, &sid);
        if (FAILED(hr)) { printf("sid hr=0x%08lx\n", (unsigned long)hr); return 1; }
    }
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
    printf("sys=%ls local=%ls\n", sys, local);

    struct opc {
        const char *nome;
        int handlelist;
        int mit_bit;   /* 0 none, 1 all, 2 ext, 3 font, 4 no_remote, 5 no_low_label */
        int childpol;
        int sorted;
        int local_ac;
        int cwd_ac;
        int child_zero;
    };
    struct opc ops[] = {
        {"E0 sec so", 0, 0, 0, 0, 0, 0, 0},
        {"E0b sec so child0", 0, 0, 0, 0, 0, 0, 1},
        {"E1 sec+handles", 1, 0, 0, 0, 0, 0, 0},
        {"E2 sec+mit(all)", 0, 1, 0, 0, 0, 0, 0},
        {"E3 sec+childpol", 0, 0, 1, 0, 0, 0, 0},
        {"E4 sec+mit ext", 0, 2, 0, 0, 0, 0, 0},
        {"E5 sec+mit font", 0, 3, 0, 0, 0, 0, 0},
        {"E6 sec+mit no_remote", 0, 4, 0, 0, 0, 0, 0},
        {"E7 sec+mit no_low_label", 0, 5, 0, 0, 0, 0, 0},
        {"E8 sec+handles+childpol", 1, 0, 1, 0, 0, 0, 0},
        {"E9 sec+handles+mit+childpol", 1, 1, 1, 0, 0, 0, 0},
        {"E10 sec so sorted+local_ac+cwd_ac", 0, 0, 0, 1, 1, 1, 0},
        {"E11 sec+handles+childpol sorted", 1, 0, 1, 1, 0, 0, 0},
    };
    for (size_t k = 0; k < sizeof ops / sizeof ops[0]; k++) {
        struct opc *o = &ops[k];
        printf("\n=== %s ===\n", o->nome);
        wchar_t copia[1200];
        swprintf(copia, 1200, L"%ls\\probe-pdf-%lu-%lu.exe", pasta_dir, (unsigned long)GetCurrentProcessId(), (unsigned long)GetCurrentThreadId());
        if (!CopyFileW(exe, copia, FALSE)) { printf("copy fail %lu\n", GetLastError()); continue; }
        printf("libera=%d\n", libera_exe(copia, sid));
        swprintf(cmd, 2300, L"\"%ls\" %ls", copia, o->child_zero ? L"--child0" : L"--child");
        int p = 0;
        if (o->sorted) {
            p += swprintf(env + p, 4096 - p, L"LOCALAPPDATA=%ls", o->local_ac ? pasta_dir : local) + 1;
            p += swprintf(env + p, 4096 - p, L"PATH=%ls\\System32", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"SystemRoot=%ls", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"windir=%ls", sys) + 1;
        } else {
            p += swprintf(env + p, 4096 - p, L"PATH=%ls\\System32", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"SystemRoot=%ls", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"windir=%ls", sys) + 1;
            p += swprintf(env + p, 4096 - p, L"LOCALAPPDATA=%ls", o->local_ac ? pasta_dir : local) + 1;
        }
        env[p] = 0;
        SECURITY_ATTRIBUTES sa = {sizeof sa, NULL, TRUE};
        HANDLE in_r = NULL, in_w = NULL, out_r = NULL, out_w = NULL;
        if (!CreatePipe(&in_r, &in_w, &sa, 65536) || !CreatePipe(&out_r, &out_w, &sa, 65536)) { printf("pipe fail %lu\n", GetLastError()); continue; }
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
        int nattrs = 1 + (o->handlelist ? 1 : 0) + (o->mit_bit ? 1 : 0) + (o->childpol ? 1 : 0);
        InitializeProcThreadAttributeList(NULL, nattrs, 0, &tam);
        LPPROC_THREAD_ATTRIBUTE_LIST at = malloc(tam);
        InitializeProcThreadAttributeList(at, nattrs, 0, &tam);
        SECURITY_CAPABILITIES caps = {.AppContainerSid = sid};
        HANDLE herda[2] = {in_r, out_w};
        DWORD64 mit = 0;
        switch (o->mit_bit) {
            case 1: mit = PROCESS_CREATION_MITIGATION_POLICY_EXTENSION_POINT_DISABLE_ALWAYS_ON | PROCESS_CREATION_MITIGATION_POLICY_FONT_DISABLE_ALWAYS_ON | PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_REMOTE_ALWAYS_ON | PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_LOW_LABEL_ALWAYS_ON; break;
            case 2: mit = PROCESS_CREATION_MITIGATION_POLICY_EXTENSION_POINT_DISABLE_ALWAYS_ON; break;
            case 3: mit = PROCESS_CREATION_MITIGATION_POLICY_FONT_DISABLE_ALWAYS_ON; break;
            case 4: mit = PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_REMOTE_ALWAYS_ON; break;
            case 5: mit = PROCESS_CREATION_MITIGATION_POLICY_IMAGE_LOAD_NO_LOW_LABEL_ALWAYS_ON; break;
        }
        DWORD sem_filhos = 1;
        UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES, &caps, sizeof caps, NULL, NULL);
        if (o->handlelist) UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, herda, sizeof herda, NULL, NULL);
        if (o->mit_bit) UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_MITIGATION_POLICY, &mit, sizeof mit, NULL, NULL);
        if (o->childpol) UpdateProcThreadAttribute(at, 0, PROC_THREAD_ATTRIBUTE_CHILD_PROCESS_POLICY, &sem_filhos, sizeof sem_filhos, NULL, NULL);
        STARTUPINFOEXW si = {0};
        si.StartupInfo.cb = sizeof si;
        si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        si.StartupInfo.hStdInput = in_r;
        si.StartupInfo.hStdOutput = out_w;
        si.lpAttributeList = at;
        DWORD fl = CREATE_SUSPENDED | CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT;
        PROCESS_INFORMATION pi = {0};
        BOOL abriu = CreateProcessW(copia, cmd, NULL, NULL, TRUE, fl, env, o->cwd_ac ? pasta_dir : sys, &si.StartupInfo, &pi);
        printf("CreateProcess=%d err=%lu\n", abriu, GetLastError());
        if (abriu) {
            BOOL ass = AssignProcessToJobObject(job, pi.hProcess);
            DWORD ae = GetLastError();
            int iso = isolado(pi.hProcess);
            printf("assign=%d err=%lu isolado=%d\n", ass, ae, iso);
            CloseHandle(in_r); in_r = NULL;
            CloseHandle(out_w); out_w = NULL;
            ResumeThread(pi.hThread);
            char out[4096]; DWORD total = 0;
            for (;;) {
                DWORD tem = 0, li2 = 0;
                if (!PeekNamedPipe(out_r, NULL, 0, NULL, &tem, NULL)) break;
                if (tem == 0) {
                    if (WaitForSingleObject(pi.hProcess, 0) == WAIT_OBJECT_0) break;
                    Sleep(5);
                    continue;
                }
                if (!ReadFile(out_r, out + total, tem > sizeof out - 1 - total ? sizeof out - 1 - total : tem, &li2, NULL)) break;
                total += li2;
                if (total >= sizeof out - 1) break;
            }
            out[total] = 0;
            WaitForSingleObject(pi.hProcess, 3000);
            DWORD cod = 0; GetExitCodeProcess(pi.hProcess, &cod);
            printf("exit=%lu out=[%s]\n", cod, out);
            TerminateProcess(pi.hProcess, 1);
            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
        }
        CloseHandle(job);
        if (in_r) CloseHandle(in_r);
        if (in_w) CloseHandle(in_w);
        if (out_r) CloseHandle(out_r);
        if (out_w) CloseHandle(out_w);
        DeleteProcThreadAttributeList(at);
        free(at);
        DeleteFileW(copia);
    }
    cofree(pasta_dir);
    FreeSid(sid);
    return 0;
}
