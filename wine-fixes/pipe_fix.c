/*
 * Wine workaround for Unity's named-pipe existence checks.
 *
 * Unity starts helper servers (the IL Post Processor runner, the Burst compiler)
 * and waits for their named pipe \\.\pipe\<name> to appear before connecting.
 * Wine cannot query attributes of, or list, the \\.\pipe\ namespace: it fails
 * with ERROR_BAD_DEV_TYPE / STATUS_BAD_DEVICE_TYPE even though the pipe itself
 * works. The waits then time out and builds hang or lose Burst code.
 *
 * This file is built into two proxy DLLs, each loaded through a per-application
 * DllOverride set by install.sh, so only the named program is affected:
 *
 *   UWI_TRIGGER -> iphlpapi.dll for Unity.ILPP.Trigger.exe
 *       The Trigger lists \\.\pipe\ via ntdll!NtQueryDirectoryFile, which it
 *       looks up with GetProcAddress. We hand it a wrapper that answers the
 *       listing when Wine reports STATUS_BAD_DEVICE_TYPE.
 *
 *   UWI_EDITOR  -> version.dll for Unity.exe
 *       Burst's editor code calls File.Exists("\\.\pipe\...") on Unity's Mono
 *       runtime. When mono-2.0-bdwgc.dll loads we redirect its
 *       GetFileAttributesW/ExW imports and answer pipe paths.
 *
 * In both cases the answer comes from WaitNamedPipeW, which Wine does support.
 * Every other call goes to Wine unchanged. The DLL's own exports pass through to
 * Wine's original DLL, kept in system32 as uwi_<name>.dll. No Unity file is
 * modified.
 */
#include <windows.h>
#include <winternl.h>

/* Built without the C runtime; the compiler still emits these for array setup. */
#pragma function(memset, memcpy)
void *memset(void *dst, int c, size_t n)
{
    volatile unsigned char *p = dst;
    while (n--) *p++ = (unsigned char)c;
    return dst;
}
void *memcpy(void *dst, const void *src, size_t n)
{
    volatile unsigned char *d = dst;
    const unsigned char *s = src;
    while (n--) *d++ = *s++;
    return dst;
}

/* ---- shared helpers ------------------------------------------------------ */

static int ieq(const char *a, const char *b)
{
    for (; *a && *b; a++, b++) {
        char x = *a, y = *b;
        if (x >= 'A' && x <= 'Z') x += 'a' - 'A';
        if (y >= 'A' && y <= 'Z') y += 'a' - 'A';
        if (x != y) return 0;
    }
    return *a == *b;
}

/* \\.\pipe\name or \\?\pipe\name */
static int is_pipe_path(LPCWSTR p)
{
    static const WCHAR tail[] = L"pipe\\";
    if (!p || p[0] != L'\\' || p[1] != L'\\' || (p[2] != L'.' && p[2] != L'?') || p[3] != L'\\') return 0;
    for (int i = 0; tail[i]; i++) {
        WCHAR c = p[4 + i];
        if (c >= L'A' && c <= L'Z') c += L'a' - L'A';
        if (c != tail[i]) return 0;
    }
    return p[9] != 0;
}

/* WaitNamedPipeW succeeds if an instance is free and times out if all are busy;
 * either way the pipe exists. A missing pipe fails with ERROR_FILE_NOT_FOUND. */
static BOOL pipe_exists(LPCWSTR path)
{
    BOOL ok = WaitNamedPipeW(path, 1);
    DWORD err = ok ? 0 : GetLastError();
    SetLastError(err);
    return ok || err == ERROR_SEM_TIMEOUT;
}

/* Redirect one import of `mod` (by DLL and function name) to `hook`.
 * Returns the previous target, or NULL if the import is not there. */
static void *patch_import(HMODULE mod, const char *dll, const char *func, void *hook)
{
    BYTE *base = (BYTE *)mod;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if (!dir.VirtualAddress) return NULL;

    for (IMAGE_IMPORT_DESCRIPTOR *imp = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir.VirtualAddress); imp->Name; imp++) {
        if (!ieq((const char *)(base + imp->Name), dll) || !imp->OriginalFirstThunk) continue;
        IMAGE_THUNK_DATA *names = (IMAGE_THUNK_DATA *)(base + imp->OriginalFirstThunk);
        IMAGE_THUNK_DATA *slots = (IMAGE_THUNK_DATA *)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, slots++) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            IMAGE_IMPORT_BY_NAME *n = (IMAGE_IMPORT_BY_NAME *)(base + names->u1.AddressOfData);
            if (!ieq((const char *)n->Name, func)) continue;
            void *prev = (void *)slots->u1.Function;
            if (prev == hook) return NULL;               /* already patched */
            DWORD old;
            if (!VirtualProtect(&slots->u1.Function, sizeof(slots->u1.Function), PAGE_READWRITE, &old)) return NULL;
            slots->u1.Function = (ULONG_PTR)hook;
            VirtualProtect(&slots->u1.Function, sizeof(slots->u1.Function), old, &old);
            return prev;
        }
    }
    return NULL;
}

/* The original DLL, kept as uwi_<name>.dll, for our pass-through exports. */
static FARPROC real_export(const char *name)
{
    static HMODULE real;
    if (!real) real = LoadLibraryW(UWI_REAL_DLL);
    return real ? GetProcAddress(real, name) : NULL;
}

/* Generic pass-through for exports whose arguments are all integers or pointers
 * (true for every iphlpapi and version function we forward). Extra arguments are
 * passed along unused, which is harmless in the x64 calling convention. */
#define PASS(name) \
    ULONG_PTR WINAPI uwi_##name(ULONG_PTR a, ULONG_PTR b, ULONG_PTR c, ULONG_PTR d, \
                                ULONG_PTR e, ULONG_PTR f, ULONG_PTR g, ULONG_PTR h) { \
        typedef ULONG_PTR (WINAPI *fn_t)(ULONG_PTR, ULONG_PTR, ULONG_PTR, ULONG_PTR, \
                                         ULONG_PTR, ULONG_PTR, ULONG_PTR, ULONG_PTR); \
        static fn_t fn; \
        if (!fn) fn = (fn_t)real_export(#name); \
        if (!fn) { SetLastError(ERROR_PROC_NOT_FOUND); return 0; } \
        return fn(a, b, c, d, e, f, g, h); \
    }

#ifdef UWI_TRIGGER
/* ---- Unity.ILPP.Trigger.exe: NtQueryDirectoryFile on \\.\pipe\ ----------- */

#define UWI_STATUS_BAD_DEVICE_TYPE ((NTSTATUS)0xC00000CBL)
#define UWI_STATUS_NO_MORE_FILES   ((NTSTATUS)0x80000006L)
#define UWI_STATUS_BUFFER_OVERFLOW ((NTSTATUS)0x80000005L)
#define UWI_FileDirectoryInformation     1
#define UWI_FileFullDirectoryInformation 2

typedef NTSTATUS (NTAPI *NtQueryDirectoryFile_fn)(HANDLE, HANDLE, PVOID, PVOID, PIO_STATUS_BLOCK,
    PVOID, ULONG, ULONG, BOOLEAN, PUNICODE_STRING, BOOLEAN);
typedef FARPROC (WINAPI *GetProcAddress_fn)(HMODULE, LPCSTR);

static NtQueryDirectoryFile_fn real_NtQueryDirectoryFile;
static GetProcAddress_fn real_GetProcAddress;
static volatile HANDLE answered;   /* listing that already returned its one entry */

/* Unity.ILPP.Trigger.exe <pipe-name> <verb> ... */
static int pipe_name_from_command_line(WCHAR *out, int cap)
{
    const WCHAR *p = GetCommandLineW();
    int arg = 0;
    while (*p) {
        while (*p == L' ' || *p == L'\t') p++;
        if (!*p) break;
        int quoted = 0, n = 0;
        while (*p && (quoted || (*p != L' ' && *p != L'\t'))) {
            if (*p == L'"') quoted = !quoted;
            else if (arg == 1 && n < cap - 1) out[n++] = *p;
            p++;
        }
        if (arg++ == 1) { out[n] = 0; return n; }
    }
    return 0;
}

static NTSTATUS done(PIO_STATUS_BLOCK iosb, NTSTATUS st, ULONG_PTR info)
{
    iosb->Status = st;
    iosb->Information = info;
    return st;
}

static NTSTATUS answer_pipe_listing(HANDLE dir, PIO_STATUS_BLOCK iosb, PVOID buf, ULONG len,
                                    ULONG cls, PUNICODE_STRING mask, BOOLEAN restart)
{
    if (cls != UWI_FileDirectoryInformation && cls != UWI_FileFullDirectoryInformation)
        return UWI_STATUS_BAD_DEVICE_TYPE;
    if (answered == dir && !restart) return done(iosb, UWI_STATUS_NO_MORE_FILES, 0);

    WCHAR name[256];
    int n = 0;
    if (mask && mask->Buffer && mask->Length && !(mask->Length == 2 && mask->Buffer[0] == L'*')) {
        n = mask->Length / sizeof(WCHAR);
        if (n > 255) n = 255;
        for (int i = 0; i < n; i++) name[i] = mask->Buffer[i];
        name[n] = 0;
    } else {
        n = pipe_name_from_command_line(name, 256);
    }

    WCHAR path[270];
    static const WCHAR prefix[] = L"\\\\.\\pipe\\";
    for (int i = 0; i < 9; i++) path[i] = prefix[i];
    for (int i = 0; i < n; i++) path[9 + i] = name[i];
    path[9 + n] = 0;
    if (n == 0 || !pipe_exists(path)) return done(iosb, UWI_STATUS_NO_MORE_FILES, 0);

    /* FILE_DIRECTORY_INFORMATION and FILE_FULL_DIR_INFORMATION share this layout;
     * the full variant adds a 4-byte EaSize before FileName. */
    ULONG name_off = cls == UWI_FileFullDirectoryInformation ? 68 : 64;
    ULONG need = name_off + n * sizeof(WCHAR);
    if (len < need) return done(iosb, UWI_STATUS_BUFFER_OVERFLOW, 0);
    BYTE *b = (BYTE *)buf;
    for (ULONG i = 0; i < name_off; i++) b[i] = 0;
    *(ULONG *)(b + 56) = FILE_ATTRIBUTE_NORMAL;      /* FileAttributes */
    *(ULONG *)(b + 60) = n * sizeof(WCHAR);          /* FileNameLength */
    WCHAR *fn = (WCHAR *)(b + name_off);
    for (int i = 0; i < n; i++) fn[i] = name[i];

    answered = dir;
    return done(iosb, 0, need);
}

static NTSTATUS NTAPI hook_NtQueryDirectoryFile(HANDLE dir, HANDLE event, PVOID apc, PVOID ctx,
    PIO_STATUS_BLOCK iosb, PVOID buf, ULONG len, ULONG cls, BOOLEAN single, PUNICODE_STRING mask,
    BOOLEAN restart)
{
    NTSTATUS st = real_NtQueryDirectoryFile(dir, event, apc, ctx, iosb, buf, len, cls, single, mask, restart);
    if (st != UWI_STATUS_BAD_DEVICE_TYPE) return st;
    return answer_pipe_listing(dir, iosb, buf, len, cls, mask, restart);
}

static FARPROC WINAPI hook_GetProcAddress(HMODULE mod, LPCSTR name)
{
    FARPROC f = real_GetProcAddress(mod, name);
    if (f && ((ULONG_PTR)name >> 16) && ieq(name, "NtQueryDirectoryFile")) {
        real_NtQueryDirectoryFile = (NtQueryDirectoryFile_fn)f;
        return (FARPROC)hook_NtQueryDirectoryFile;
    }
    return f;
}

static void on_attach(void)
{
    void *prev = patch_import(GetModuleHandleW(NULL), "kernel32.dll", "GetProcAddress", hook_GetProcAddress);
    if (prev) real_GetProcAddress = (GetProcAddress_fn)prev;
}

PASS(ConvertInterfaceLuidToIndex)
PASS(ConvertInterfaceNameToLuidW)
PASS(GetNetworkParams)
PASS(GetPerAdapterInfo)
PASS(GetAdaptersAddresses)
#endif /* UWI_TRIGGER */

#ifdef UWI_EDITOR
/* ---- Unity.exe: File.Exists on \\.\pipe\ in Unity's Mono runtime -------- */

typedef DWORD (WINAPI *GetFileAttributesW_fn)(LPCWSTR);
typedef BOOL (WINAPI *GetFileAttributesExW_fn)(LPCWSTR, GET_FILEEX_INFO_LEVELS, LPVOID);
static GetFileAttributesW_fn real_GetFileAttributesW;
static GetFileAttributesExW_fn real_GetFileAttributesExW;

static DWORD WINAPI hook_GetFileAttributesW(LPCWSTR path)
{
    if (!is_pipe_path(path)) return real_GetFileAttributesW(path);
    if (pipe_exists(path)) { SetLastError(ERROR_SUCCESS); return FILE_ATTRIBUTE_NORMAL; }
    SetLastError(ERROR_FILE_NOT_FOUND);
    return INVALID_FILE_ATTRIBUTES;
}

static BOOL WINAPI hook_GetFileAttributesExW(LPCWSTR path, GET_FILEEX_INFO_LEVELS level, LPVOID info)
{
    if (!is_pipe_path(path)) return real_GetFileAttributesExW(path, level, info);
    if (!pipe_exists(path)) { SetLastError(ERROR_FILE_NOT_FOUND); return FALSE; }
    if (info) {
        BYTE *b = (BYTE *)info;
        for (int i = 0; i < (int)sizeof(WIN32_FILE_ATTRIBUTE_DATA); i++) b[i] = 0;
        ((WIN32_FILE_ATTRIBUTE_DATA *)info)->dwFileAttributes = FILE_ATTRIBUTE_NORMAL;
    }
    SetLastError(ERROR_SUCCESS);
    return TRUE;
}

/* Managed File.Exists reaches GetFileAttributesExW through a P/Invoke, which Mono
 * resolves at runtime with GetProcAddress; Mono's own code uses its import table.
 * Cover both. */
typedef FARPROC (WINAPI *GetProcAddress_fn)(HMODULE, LPCSTR);
static GetProcAddress_fn real_GetProcAddress;

static FARPROC WINAPI hook_GetProcAddress(HMODULE mod, LPCSTR name)
{
    FARPROC f = real_GetProcAddress(mod, name);
    if (!f || !((ULONG_PTR)name >> 16)) return f;
    if (ieq(name, "GetFileAttributesExW")) {
        if (!real_GetFileAttributesExW) real_GetFileAttributesExW = (GetFileAttributesExW_fn)f;
        return (FARPROC)hook_GetFileAttributesExW;
    }
    if (ieq(name, "GetFileAttributesW")) {
        if (!real_GetFileAttributesW) real_GetFileAttributesW = (GetFileAttributesW_fn)f;
        return (FARPROC)hook_GetFileAttributesW;
    }
    return f;
}

static void patch_mono(HMODULE mono)
{
    void *prev;
    if ((prev = patch_import(mono, "kernel32.dll", "GetFileAttributesW", hook_GetFileAttributesW)))
        real_GetFileAttributesW = (GetFileAttributesW_fn)prev;
    if ((prev = patch_import(mono, "kernel32.dll", "GetFileAttributesExW", hook_GetFileAttributesExW)))
        real_GetFileAttributesExW = (GetFileAttributesExW_fn)prev;
    if ((prev = patch_import(mono, "kernel32.dll", "GetProcAddress", hook_GetProcAddress)))
        real_GetProcAddress = (GetProcAddress_fn)prev;
}

/* LdrRegisterDllNotification types (not in the public SDK headers). */
typedef struct {
    ULONG Flags;
    const UNICODE_STRING *FullDllName;
    const UNICODE_STRING *BaseDllName;
    PVOID DllBase;
    ULONG SizeOfImage;
} UWI_DLL_NOTIFICATION_DATA;
typedef VOID (CALLBACK *UWI_DLL_NOTIFICATION)(ULONG, const UWI_DLL_NOTIFICATION_DATA *, PVOID);
typedef NTSTATUS (NTAPI *LdrRegisterDllNotification_fn)(ULONG, UWI_DLL_NOTIFICATION, PVOID, PVOID *);

static int is_mono(const UNICODE_STRING *name)
{
    static const WCHAR want[] = L"mono-2.0-bdwgc.dll";
    int n = name ? name->Length / sizeof(WCHAR) : 0;
    if (n != (int)(sizeof(want) / sizeof(WCHAR)) - 1) return 0;
    for (int i = 0; i < n; i++) {
        WCHAR c = name->Buffer[i];
        if (c >= L'A' && c <= L'Z') c += L'a' - L'A';
        if (c != want[i]) return 0;
    }
    return 1;
}

/* Wine fires this after the DLL's imports are resolved, right before its DllMain. */
static VOID CALLBACK on_dll_loaded(ULONG reason, const UWI_DLL_NOTIFICATION_DATA *data, PVOID ctx)
{
    (void)ctx;
    if (reason == 1 /* LDR_DLL_NOTIFICATION_REASON_LOADED */ && is_mono(data->BaseDllName))
        patch_mono((HMODULE)data->DllBase);
}

static void on_attach(void)
{
    HMODULE mono = GetModuleHandleW(L"mono-2.0-bdwgc.dll");
    if (mono) patch_mono(mono);
    LdrRegisterDllNotification_fn reg =
        (LdrRegisterDllNotification_fn)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "LdrRegisterDllNotification");
    PVOID cookie;
    if (reg) reg(0, on_dll_loaded, NULL, &cookie);
}

PASS(GetFileVersionInfoA)
PASS(GetFileVersionInfoExA)
PASS(GetFileVersionInfoExW)
PASS(GetFileVersionInfoSizeA)
PASS(GetFileVersionInfoSizeExA)
PASS(GetFileVersionInfoSizeExW)
PASS(GetFileVersionInfoSizeW)
PASS(GetFileVersionInfoW)
PASS(VerFindFileA)
PASS(VerFindFileW)
PASS(VerInstallFileA)
PASS(VerInstallFileW)
PASS(VerLanguageNameA)
PASS(VerLanguageNameW)
PASS(VerQueryValueA)
PASS(VerQueryValueW)
#endif /* UWI_EDITOR */

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(inst);
        on_attach();
    }
    return TRUE;
}
