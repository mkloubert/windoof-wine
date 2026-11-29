// WinDoof
// Copyright (C) 2026  Marcel Joachim Kloubert
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

// winmm.dll proxy that fixes the black Steam window under Wine on macOS.
//
// Why: Steam's UI is Chromium (steamwebhelper.exe). Chromium draws in a
// separate GPU process into a window of the browser process. Wine's macOS
// driver cannot show that, so the window stays black. With --in-process-gpu
// Chromium draws in the browser process, and Wine can show it. Steam has no
// way to pass that flag, so this DLL adds it. The idea comes from the
// winmm proxy of homecla/sommelier (AGPL-3.0-or-later). This is our own code.
//
// How it is installed (by windoof, see README.md):
//   - this file is system32\winmm.dll,
//   - Wine's own winmm.dll is system32\winmm_orig.dll,
//   - HKCU\Software\Wine\AppDefaults\steamwebhelper.exe\DllOverrides
//     winmm = native,builtin
// So only steamwebhelper.exe loads this DLL. Every other program keeps
// Wine's builtin winmm.dll. Every export forwards to winmm_orig.dll
// (winmm.def, made by gen-def.sh from Wine's winmm.spec).
//
// What it does, in DllMain on DLL_PROCESS_ATTACH (before the exe's own code
// runs), only when ALL of these are true:
//   - the exe's base name is steamwebhelper.exe (case does not matter),
//   - the command line has no "--type=" (so it is the main browser process,
//     not a renderer, GPU or utility child),
//   - the command line has no "--in-process-gpu" yet.
// Then it adds " --in-process-gpu" to the end of the command line, so that
// GetCommandLineW and GetCommandLineA both return the new line. In every
// other case it does nothing.
//
// How the new line reaches GetCommandLineW and GetCommandLineA:
//   Wine's kernelbase (dlls/kernelbase/process.c, init_startup_info) copies
//   the command line pointers into two static variables when the process
//   starts:
//       command_lineW = params->CommandLine.Buffer;
//       command_lineA = <ANSI copy of it>;
//   and GetCommandLineW/A just return them. So changing the PEB alone is not
//   enough. We do this:
//   1. Read the old pointers with GetCommandLineW() and GetCommandLineA().
//   2. Build the new W and A lines on the process heap.
//   3. Point the PEB's ProcessParameters->CommandLine at the new W line.
//   4. Look through the writable data sections of kernelbase.dll and
//      kernel32.dll for pointer slots that hold exactly the old W or old A
//      pointer, and store the new pointer there.
//   5. Call GetCommandLineW() and GetCommandLineA() again and remember in
//      a static variable whether both return the new lines. Nothing is
//      printed: OutputDebugString can wait on a lock, and DllMain runs under
//      the loader lock. test/run-tests.sh checks the result from outside.
//   We only change data, never code: no hook and no patched instructions.
//   It does not depend on how the compiler built GetCommandLineW. A slot
//   that holds the exact address of the command line is a copy of the
//   command line, so pointing it at the new line is what we want.
//   Copies that the C runtime of another DLL made before we ran are not
//   changed. Chromium reads GetCommandLineW, so that is fine.

#include <windows.h>
#include <winternl.h>

static const WCHAR flag_w[] = L" --in-process-gpu";
static const char flag_a[] = " --in-process-gpu";
static const WCHAR target_exe[] = L"steamwebhelper.exe";

// TRUE when step 5 saw both new lines. Only for a debugger; nothing reads it.
static volatile BOOL cmdline_patched;

// Length of the flag without the leading space and the NUL.
#define FLAG_NAME_CHARS (sizeof(flag_w) / sizeof(WCHAR) - 2)

static SIZE_T str_len_a(const char *s)
{
    SIZE_T n = 0;
    while (s[n])
        n++;
    return n;
}

static WCHAR ascii_lower(WCHAR c)
{
    return (c >= L'A' && c <= L'Z') ? (WCHAR)(c - L'A' + L'a') : c;
}

// True if needle (NUL-terminated) is found in the first len chars of hay.
static BOOL contains_w(const WCHAR *hay, SIZE_T len, const WCHAR *needle, SIZE_T needle_len)
{
    if (needle_len == 0 || len < needle_len)
        return needle_len == 0;
    for (SIZE_T i = 0; i + needle_len <= len; i++) {
        SIZE_T j = 0;
        while (j < needle_len && hay[i + j] == needle[j])
            j++;
        if (j == needle_len)
            return TRUE;
    }
    return FALSE;
}

// True if the base name of the running exe is steamwebhelper.exe,
// compared without case.
static BOOL is_steam_webhelper_exe(void)
{
    const DWORD size = 32768;
    WCHAR *path = HeapAlloc(GetProcessHeap(), 0, size * sizeof(WCHAR));
    BOOL ok = FALSE;
    if (!path)
        return FALSE;
    DWORD n = GetModuleFileNameW(NULL, path, size);
    if (n > 0 && n < size) {
        const WCHAR *base = path;
        for (DWORD i = 0; i < n; i++)
            if (path[i] == L'\\' || path[i] == L'/')
                base = path + i + 1;
        SIZE_T i = 0;
        while (base[i] && target_exe[i] && ascii_lower(base[i]) == target_exe[i])
            i++;
        ok = base[i] == 0 && target_exe[i] == 0;
    }
    HeapFree(GetProcessHeap(), 0, path);
    return ok;
}

// Replaces every pointer slot in the writable data sections of mod that
// holds old_ptr with new_ptr. Returns the number of slots changed.
static int replace_pointer_in_module(HMODULE mod, const void *old_ptr, void *new_ptr)
{
    BYTE *base = (BYTE *)mod;
    int changed = 0;
    if (!mod || !old_ptr)
        return 0;

    IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE)
        return 0;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE)
        return 0;

    IMAGE_SECTION_HEADER *sec = IMAGE_FIRST_SECTION(nt);
    for (WORD s = 0; s < nt->FileHeader.NumberOfSections; s++) {
        DWORD ch = sec[s].Characteristics;
        if (!(ch & IMAGE_SCN_MEM_READ) || !(ch & IMAGE_SCN_MEM_WRITE) || (ch & IMAGE_SCN_MEM_EXECUTE))
            continue;
        SIZE_T size = sec[s].Misc.VirtualSize ? sec[s].Misc.VirtualSize : sec[s].SizeOfRawData;
        BYTE *start = base + sec[s].VirtualAddress;
        BYTE *end = start + size;

        // Walk the section region by region, and only touch committed
        // pages that we may write.
        BYTE *p = start;
        while (p < end) {
            MEMORY_BASIC_INFORMATION mbi;
            if (!VirtualQuery(p, &mbi, sizeof(mbi)))
                break;
            BYTE *region_end = (BYTE *)mbi.BaseAddress + mbi.RegionSize;
            if (region_end > end)
                region_end = end;
            DWORD prot = mbi.Protect & 0xff;
            BOOL writable = prot == PAGE_READWRITE || prot == PAGE_WRITECOPY;
            if (mbi.State == MEM_COMMIT && writable && !(mbi.Protect & PAGE_GUARD)) {
                // Pointer slots are aligned to the pointer size.
                ULONG_PTR a = ((ULONG_PTR)p + sizeof(void *) - 1) & ~(ULONG_PTR)(sizeof(void *) - 1);
                for (void **slot = (void **)a; (BYTE *)(slot + 1) <= region_end; slot++) {
                    if (*slot == old_ptr) {
                        *slot = new_ptr;
                        changed++;
                    }
                }
            }
            if (region_end <= p)
                break;
            p = region_end;
        }
    }
    return changed;
}

static void append_flag(void)
{
    UNICODE_STRING *cl = &NtCurrentTeb()->ProcessEnvironmentBlock->ProcessParameters->CommandLine;
    if (!cl->Buffer)
        return;
    SIZE_T old_chars = cl->Length / sizeof(WCHAR);

    if (!is_steam_webhelper_exe())
        return;
    if (contains_w(cl->Buffer, old_chars, L"--type=", 7))
        return;
    if (contains_w(cl->Buffer, old_chars, flag_w + 1, FLAG_NAME_CHARS))
        return;

    const SIZE_T flag_chars = sizeof(flag_w) / sizeof(WCHAR) - 1;
    const SIZE_T total = old_chars + flag_chars;
    // UNICODE_STRING lengths are USHORT byte counts.
    if ((total + 1) * sizeof(WCHAR) > 0xfffe)
        return;

    WCHAR *old_w = GetCommandLineW();
    char *old_a = GetCommandLineA();

    WCHAR *new_w = HeapAlloc(GetProcessHeap(), 0, (total + 1) * sizeof(WCHAR));
    if (!new_w)
        return;
    CopyMemory(new_w, cl->Buffer, old_chars * sizeof(WCHAR));
    CopyMemory(new_w + old_chars, flag_w, flag_chars * sizeof(WCHAR));
    new_w[total] = 0;

    // The A line is the old A line plus the flag (plain ASCII), so its
    // conversion stays exactly as Wine made it.
    char *new_a = NULL;
    if (old_a) {
        SIZE_T a_chars = str_len_a(old_a);
        SIZE_T fa_chars = sizeof(flag_a) - 1;
        new_a = HeapAlloc(GetProcessHeap(), 0, a_chars + fa_chars + 1);
        if (new_a) {
            CopyMemory(new_a, old_a, a_chars);
            CopyMemory(new_a + a_chars, flag_a, fa_chars);
            new_a[a_chars + fa_chars] = 0;
        }
    }

    // Step 3: the PEB.
    const WCHAR *peb_old = cl->Buffer;
    cl->Buffer = new_w;
    cl->Length = (USHORT)(total * sizeof(WCHAR));
    cl->MaximumLength = (USHORT)((total + 1) * sizeof(WCHAR));

    // Step 4: the cached copies in kernelbase (and kernel32, in case an
    // older Wine keeps them there).
    HMODULE mods[2] = { GetModuleHandleW(L"kernelbase.dll"), GetModuleHandleW(L"kernel32.dll") };
    for (int m = 0; m < 2; m++) {
        if (!mods[m] || (m == 1 && mods[1] == mods[0]))
            continue;
        if (old_w)
            replace_pointer_in_module(mods[m], old_w, new_w);
        if (peb_old != old_w)
            replace_pointer_in_module(mods[m], peb_old, new_w);
        if (old_a && new_a)
            replace_pointer_in_module(mods[m], old_a, new_a);
    }

    // Step 5: check (no output under the loader lock, see above).
    cmdline_patched = GetCommandLineW() == new_w && (!new_a || GetCommandLineA() == new_a);
}

BOOL WINAPI DllMain(HINSTANCE instance, DWORD reason, LPVOID reserved)
{
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(instance);
        append_flag();
    }
    return TRUE;
}
