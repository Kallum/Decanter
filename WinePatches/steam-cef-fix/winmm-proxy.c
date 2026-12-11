/*
 * Decanter's fix for Steam's black window under Wine on macOS.
 *
 * Steam's browser helper (steamwebhelper.exe, Chromium/CEF) draws through a cross-process GPU
 * surface that Wine's macOS driver can't present, so its windows stay black. Steam forwards
 * -cef-disable-gpu but drops the single-process switch the window also needs.
 *
 * This DLL stands in for winmm.dll, which steamwebhelper.exe imports, and only for that program:
 * Decanter installs it in the Steam bottle's system32 and sets a per-program DLL override
 * (HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides, winmm=native,builtin). Every
 * other program in the bottle keeps Wine's own winmm. All winmm functions are forwarded to an
 * unmodified copy of Wine's winmm (winmm_orig.dll, see winmm.def).
 *
 * While the helper is loading, before any of Steam's code runs, it appends Chromium switches to
 * the process command line that GetCommandLineW() and Chromium read. Steam's own files are never
 * changed, so Steam's updates and file checks keep working normally.
 *
 * It also makes quitting the helper from the Dock shut Steam down (see watch_quit below).
 *
 * Build: Scripts/build-steam-cef-fix.sh
 */
#include <windows.h>
#include <winternl.h>
#include <string.h>
#include <wchar.h>

volatile const char DECANTER_STEAM_CEF_FIX[] = "DECANTER_STEAM_CEF_FIX_V1";

static const wchar_t *const switches[] = {
    L"--disable-gpu",
    L"--disable-gpu-compositing",
    L"--single-process",
    L"--no-sandbox",
    /* Lighter software drawing: more tile-drawing threads and no animated scrolling (every frame is
     * drawn in software). No --disable-features: Steam passes its own list, which this would replace. */
    L"--num-raster-threads=4",
    L"--disable-smooth-scrolling",
};

/* True if `line` already contains `word` as a whole space-separated argument. */
static BOOL has_switch(const wchar_t *line, const wchar_t *word) {
    size_t length = wcslen(word);
    for (const wchar_t *at = wcsstr(line, word); at; at = wcsstr(at + 1, word)) {
        BOOL starts = at == line || at[-1] == L' ' || at[-1] == L'\t';
        BOOL ends = at[length] == L'\0' || at[length] == L' ' || at[length] == L'\t';
        if (starts && ends) return TRUE;
    }
    return FALSE;
}

/*
 * Wine's kernelbase GetCommandLineW() returns a pointer it saved when the process started
 * ("mov rax, [rip+disp32]; ret"), not the live PEB field. Point that saved pointer at the new
 * command line too. Only data is changed, never code, and only when the function is exactly that
 * 8-byte form and the pointer still holds the original command line; otherwise nothing is touched.
 */
static void update_saved_command_line(const wchar_t *original, wchar_t *updated) {
    HMODULE kernelbase = GetModuleHandleW(L"kernelbase.dll");
    if (!kernelbase) return;
    const unsigned char *code = (const unsigned char *)GetProcAddress(kernelbase, "GetCommandLineW");
    if (!code || code[0] != 0x48 || code[1] != 0x8B || code[2] != 0x05 || code[7] != 0xC3) return;
    INT32 displacement;
    memcpy(&displacement, code + 3, sizeof displacement);
    wchar_t **saved = (wchar_t **)(code + 7 + displacement);
    if (*saved == original) *saved = updated;
}

/* Returns TRUE in Steam's main browser-helper process (the one that owns Steam's windows). */
static BOOL add_switches(void) {
    wchar_t self[MAX_PATH];
    DWORD size = GetModuleFileNameW(NULL, self, MAX_PATH);
    if (!size || size >= MAX_PATH) return FALSE;
    const wchar_t *name = wcsrchr(self, L'\\');
    name = name ? name + 1 : self;
    if (_wcsicmp(name, L"steamwebhelper.exe") != 0) return FALSE;   /* only Steam's browser helper */

    UNICODE_STRING *line = &NtCurrentTeb()->ProcessEnvironmentBlock->ProcessParameters->CommandLine;
    if (!line->Buffer) return FALSE;
    /* Chromium's child processes carry --type= and inherit their settings from the browser process. */
    if (wcsstr(line->Buffer, L"--type=")) return FALSE;

    size_t length = line->Length / sizeof(wchar_t);
    size_t extra = 0;
    for (size_t i = 0; i < sizeof(switches) / sizeof(*switches); i++) {
        if (!has_switch(line->Buffer, switches[i])) extra += 1 + wcslen(switches[i]);
    }
    if (!extra) return TRUE;

    /* Lives for the whole process, like the original command line. */
    wchar_t *updated = HeapAlloc(GetProcessHeap(), 0, (length + extra + 1) * sizeof(wchar_t));
    if (!updated) return TRUE;
    wmemcpy(updated, line->Buffer, length);
    size_t at = length;
    for (size_t i = 0; i < sizeof(switches) / sizeof(*switches); i++) {
        if (has_switch(line->Buffer, switches[i])) continue;
        updated[at++] = L' ';
        size_t n = wcslen(switches[i]);
        wmemcpy(updated + at, switches[i], n);
        at += n;
    }
    updated[at] = L'\0';
    update_saved_command_line(line->Buffer, updated);
    line->Buffer = updated;
    line->Length = (USHORT)(at * sizeof(wchar_t));
    line->MaximumLength = (USHORT)((at + 1) * sizeof(wchar_t));
    return TRUE;
}

/*
 * Quitting from the Dock (or Cmd-Q). The helper owns Steam's windows, so macOS shows it as the
 * Steam ("wine") Dock icon. Quit makes Wine send WM_QUERYENDSESSION to the helper's windows and
 * then end only the helper, and Steam would just start a new one. So when the helper is asked
 * to end its session, ask Steam itself to shut down with Steam's own `steam.exe -shutdown`.
 */
static HHOOK quit_hook;
static volatile LONG shutdown_requested;

/* True while the Steam process that started this helper (-steampid=N) is still running. Without
 * this, `steam.exe -shutdown` would start Steam if it had already closed. */
static BOOL steam_is_running(void) {
    const wchar_t *at = wcsstr(GetCommandLineW(), L"-steampid=");
    if (!at) return FALSE;
    DWORD pid = 0;
    for (at += wcslen(L"-steampid="); *at >= L'0' && *at <= L'9'; at++) pid = pid * 10 + (DWORD)(*at - L'0');
    if (!pid) return FALSE;
    HANDLE steam = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (!steam) return FALSE;
    BOOL running = WaitForSingleObject(steam, 0) == WAIT_TIMEOUT;
    CloseHandle(steam);
    return running;
}

static void request_steam_shutdown(void) {
    if (InterlockedExchange(&shutdown_requested, 1)) return;
    if (!steam_is_running()) return;
    /* …\Steam\bin\cef\cef.win64\steamwebhelper.exe → …\Steam\steam.exe */
    wchar_t steam[MAX_PATH + 16];
    DWORD size = GetModuleFileNameW(NULL, steam, MAX_PATH);
    if (!size || size >= MAX_PATH) return;
    for (int i = 0; i < 4; i++) {
        wchar_t *slash = wcsrchr(steam, L'\\');
        if (!slash) return;
        *slash = L'\0';
    }
    wchar_t directory[MAX_PATH];
    wcscpy(directory, steam);
    wcscat(steam, L"\\steam.exe");
    if (GetFileAttributesW(steam) == INVALID_FILE_ATTRIBUTES) return;

    wchar_t command[MAX_PATH + 32];
    command[0] = L'"';
    wcscpy(command + 1, steam);
    wcscat(command, L"\" -shutdown");
    STARTUPINFOW startup = { .cb = sizeof startup };
    PROCESS_INFORMATION process;
    if (CreateProcessW(steam, command, NULL, NULL, FALSE, 0, NULL, directory, &startup, &process)) {
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
    }
}

static LRESULT CALLBACK watch_quit(int code, WPARAM wparam, LPARAM lparam) {
    if (code == HC_ACTION) {
        const CWPSTRUCT *message = (const CWPSTRUCT *)lparam;
        if (message->message == WM_QUERYENDSESSION ||
            (message->message == WM_ENDSESSION && message->wParam)) {
            request_steam_shutdown();
        }
    }
    return CallNextHookEx(quit_hook, code, wparam, lparam);
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(instance);
        if (add_switches()) {
            /* Chromium's UI thread is the main thread, which owns Steam's windows. */
            quit_hook = SetWindowsHookExW(WH_CALLWNDPROC, watch_quit, NULL, GetCurrentThreadId());
        }
    }
    return TRUE;
}
