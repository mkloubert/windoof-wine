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

// Test program for the winmm.dll proxy (see run-tests.sh).
//
// It imports winmm.dll, so the proxy (or Wine's own winmm) is loaded before
// main() runs. It prints one line per value, as UTF-8:
//
//   W1:<GetCommandLineW()>
//   A1:<GetCommandLineA()>
//   P1:<the command line in the PEB (process parameters)>
//   PROXY:<1 if winmm_orig.dll is loaded, so the proxy is in use, else 0>
//   ORD2:<1 if winmm.dll's ordinal-only export 2 resolves at run time, else 0>
//   W2:<GetCommandLineW() after LoadLibrary("winmm.dll") again>
//   A2:<GetCommandLineA() after that>
//
// run-tests.sh copies it under several names (steamwebhelper.exe,
// other.exe, ...) and checks the lines.

#include <windows.h>
#include <winternl.h>
#include <mmsystem.h>

static void put_bytes(const char *s, DWORD n)
{
    DWORD written;
    if (s && n)
        WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), s, n, &written, NULL);
}

static void put_str(const char *s)
{
    if (s)
        put_bytes(s, (DWORD)lstrlenA(s));
}

static void put_wide_line(const char *tag, const WCHAR *w, int chars)
{
    put_str(tag);
    if (w && chars != 0) {
        int n = WideCharToMultiByte(CP_UTF8, 0, w, chars, NULL, 0, NULL, NULL);
        if (n > 0) {
            char *buf = HeapAlloc(GetProcessHeap(), 0, (SIZE_T)n);
            if (buf) {
                WideCharToMultiByte(CP_UTF8, 0, w, chars, buf, n, NULL, NULL);
                // With chars == -1 the result ends with a NUL: do not print it.
                put_bytes(buf, (DWORD)(chars == -1 ? n - 1 : n));
                HeapFree(GetProcessHeap(), 0, buf);
            }
        }
    }
    put_str("\n");
}

static void put_ansi_line(const char *tag, const char *a)
{
    put_str(tag);
    put_str(a);
    put_str("\n");
}

static void print_lines(int round)
{
    put_wide_line(round == 1 ? "W1:" : "W2:", GetCommandLineW(), -1);
    put_ansi_line(round == 1 ? "A1:" : "A2:", GetCommandLineA());
}

int main(void)
{
    // A real call, so that winmm.dll stays a real import of this program.
    volatile DWORD now = timeGetTime();
    (void)now;

    print_lines(1);

    const UNICODE_STRING *cl = &NtCurrentTeb()->ProcessEnvironmentBlock->ProcessParameters->CommandLine;
    put_wide_line("P1:", cl->Buffer, (int)(cl->Length / sizeof(WCHAR)));

    put_str(GetModuleHandleW(L"winmm_orig.dll") ? "PROXY:1\n" : "PROXY:0\n");

    // Ordinal 2 (PlaySoundA) is forwarded as "winmm_orig.#2". Resolve it
    // at run time to prove that the ordinal forward works.
    HMODULE winmm = GetModuleHandleW(L"winmm.dll");
    put_str(winmm && GetProcAddress(winmm, MAKEINTRESOURCEA(2)) ? "ORD2:1\n" : "ORD2:0\n");

    // Loading the DLL again must not change the line again.
    LoadLibraryW(L"winmm.dll");
    print_lines(2);
    return 0;
}
