#!/usr/bin/env bash
# WinDoof
# Copyright (C) 2026  Marcel Joachim Kloubert
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# run-tests.sh [BUILD_DIR]
#
# Tests the winmm.dll proxy under Wine, in a new temporary prefix.
# BUILD_DIR is the OUT of build.sh (default: steamfix/build).
#
# Setup, like windoof does it:
#   - system32\winmm.dll       = the proxy
#   - system32\winmm_orig.dll  = Wine's own (builtin) winmm.dll
#   - AppDefaults\<exe>\DllOverrides winmm = native,builtin
#     for steamwebhelper.exe, and for other.exe and notsteamwebhelper.exe,
#     so that those two load the proxy too and must stay unchanged.
#     plain.exe has no override and must keep Wine's builtin winmm.
#
# The test program (test/cmdline.c) prints GetCommandLineW (W1), GetCommandLineA
# (A1), the PEB command line (P1), whether the proxy is loaded (PROXY),
# whether winmm.dll's ordinal 2 resolves (ORD2), and W2/A2 after loading
# winmm.dll again.
#
# Run it with a display. On a server without one: xvfb-run -a run-tests.sh
#
# Environment:
#   WINE, WINESERVER  Wine binaries (found on their own if not set)
#   WINMM_ORIG        Wine's builtin winmm.dll (found on their own if not set)
#   WINEDEBUG         default err+all, so loader errors land in the .err files
#   KEEP=1            keep the temporary folder for a look after the run
#
# Exit code 0 when every check passes, 1 when a check fails.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
BUILD=$(cd "${1:-$HERE/../build}" && pwd)
PROXY="$BUILD/steam-webhelper/x86_64-windows/winmm.dll"
TESTEXE="$BUILD/test/cmdline.exe"
FLAG="--in-process-gpu"

[ -f "$PROXY" ] || { echo "error: no proxy at $PROXY (run build.sh first)" >&2; exit 1; }
[ -f "$TESTEXE" ] || { echo "error: no test program at $TESTEXE (run build.sh first)" >&2; exit 1; }

# --- find Wine (64-bit) ------------------------------------------------------
first_of() {
  local c
  for c in "$@"; do
    if [ -n "$c" ] && command -v "$c" >/dev/null 2>&1; then
      command -v "$c"
      return 0
    fi
  done
  return 1
}
WINE=${WINE:-$(first_of wine64 /usr/lib/wine/wine64 wine || true)}
WINESERVER=${WINESERVER:-$(first_of wineserver /usr/lib/wine/wineserver64 /usr/lib/wine/wineserver || true)}
[ -n "$WINE" ] || { echo "error: wine not found (set WINE)" >&2; exit 1; }
[ -n "$WINESERVER" ] || { echo "error: wineserver not found (set WINESERVER)" >&2; exit 1; }
echo "wine: $WINE ($("$WINE" --version 2>/dev/null || echo unknown))"

# --- temporary prefix ----------------------------------------------------------
T=$(mktemp -d "${TMPDIR:-/tmp}/whfix-test.XXXXXX")
export WINEPREFIX="$T/prefix"
export WINEARCH=win64
export WINEDEBUG=${WINEDEBUG:-err+all}
unset WINEDLLOVERRIDES

cleanup() {
  "$WINESERVER" -k >/dev/null 2>&1 || true
  if [ "${KEEP:-}" = "1" ]; then
    echo "kept: $T"
  else
    # Only the folder that mktemp made for this run.
    case "$T" in
      */whfix-test.*) rm -rf -- "$T" ;;
    esac
  fi
}
trap cleanup EXIT

echo "prefix: $WINEPREFIX"
# No Mono or Gecko dialogs while the prefix is made.
WINEDLLOVERRIDES="mscoree,mshtml=" "$WINE" wineboot --init >"$T/wineboot.log" 2>&1 || {
  cat "$T/wineboot.log" >&2
  echo "error: wineboot failed" >&2
  exit 1
}
"$WINESERVER" -w

SYS="$WINEPREFIX/drive_c/windows/system32"
[ -f "$SYS/winmm.dll" ] || { echo "error: no winmm.dll in $SYS" >&2; exit 1; }

# Wine's builtin winmm.dll: the same file windoof copies from the runtime
# (lib/wine/x86_64-windows/winmm.dll). Fall back to the copy in the new prefix.
if [ -z "${WINMM_ORIG:-}" ]; then
  for c in /usr/lib/x86_64-linux-gnu/wine/x86_64-windows/winmm.dll \
           /usr/lib/wine/x86_64-windows/winmm.dll \
           /usr/lib64/wine/x86_64-windows/winmm.dll \
           "$(dirname "$WINE")/../lib/wine/x86_64-windows/winmm.dll" \
           "$SYS/winmm.dll"; do
    if [ -f "$c" ]; then WINMM_ORIG=$c; break; fi
  done
fi
echo "builtin winmm: $WINMM_ORIG"
cp -- "$WINMM_ORIG" "$SYS/winmm_orig.dll"
cp -- "$PROXY" "$SYS/winmm.dll"

for app in steamwebhelper.exe other.exe notsteamwebhelper.exe; do
  "$WINE" reg add 'HKCU\Software\Wine\AppDefaults\'"$app"'\DllOverrides' \
    /v winmm /t REG_SZ /d native,builtin /f >>"$T/reg.log" 2>&1 || {
    cat "$T/reg.log" >&2
    echo "error: reg add failed for $app" >&2
    exit 1
  }
done
"$WINESERVER" -w

# Copies of the test program. Some folders have a space or an umlaut.
D="$WINEPREFIX/drive_c/whtest"
mkdir -p "$D/a" "$D/b c" "$D/ü"
cp "$TESTEXE" "$D/a/steamwebhelper.exe"
cp "$TESTEXE" "$D/b c/SteamWebHelper.EXE"
cp "$TESTEXE" "$D/ü/other.exe"
cp "$TESTEXE" "$D/a/notsteamwebhelper.exe"
cp "$TESTEXE" "$D/a/plain.exe"

# --- helpers --------------------------------------------------------------------
FAILS=0
CASES=0
OUTDIR="$T/out"
mkdir -p "$OUTDIR"

pass() { echo "  ok:   $*"; }
fail() { echo "  FAIL: $*"; FAILS=$((FAILS + 1)); }

# count TEXT: how often FLAG is in TEXT.
count() {
  local text=$1 rest
  rest=${text//"$FLAG"/}
  echo $(( (${#text} - ${#rest}) / ${#FLAG} ))
}

# get NAME KEY: the value of line "KEY:..." of the output of case NAME.
get() {
  awk -v key="$2:" 'index($0, key) == 1 { s = substr($0, length(key) + 1); sub(/\r$/, "", s); print s; exit }' "$OUTDIR/$1.txt"
}

# run NAME EXE ARGS...: runs one case and stores its output.
run() {
  local name=$1 exe=$2
  shift 2
  CASES=$((CASES + 1))
  echo "case $name: $(basename "$exe") $*"
  if ! "$WINE" "$exe" "$@" >"$OUTDIR/$name.txt" 2>"$OUTDIR/$name.err"; then
    fail "$name: the program did not exit with 0"
    sed 's/^/    /' "$OUTDIR/$name.err"
  fi
  sed 's/^/    /' "$OUTDIR/$name.txt"
}

# expect_proxy NAME 0|1: also checks that winmm.dll's ordinal 2 resolves
# (with the proxy it is the forward "winmm_orig.#2").
expect_proxy() {
  local got
  got=$(get "$1" PROXY)
  if [ "$got" = "$2" ]; then pass "$1: PROXY:$2"; else fail "$1: PROXY is '$got', want '$2'"; fi
  got=$(get "$1" ORD2)
  if [ "$got" = "1" ]; then pass "$1: ORD2:1"; else fail "$1: ORD2 is '$got', want '1' (ordinal 2 does not resolve)"; fi
}

# args_of LINE: the command line without the program (up to the first space).
args_of() {
  echo "${1#* }"
}

# expect_added NAME: the flag is at the end of W1 and A1, exactly once, and
# P1, W2 and A2 agree.
expect_added() {
  local name=$1 key line
  for key in W1 A1 P1 W2 A2; do
    line=$(get "$name" "$key")
    if [ "$(count "$line")" != 1 ]; then
      fail "$name: $key has the flag $(count "$line") times, want 1"
    elif [ "${line%" $FLAG"}" = "$line" ]; then
      fail "$name: $key does not end with ' $FLAG'"
    else
      pass "$name: $key ends with the flag, once"
    fi
  done
  [ "$(get "$name" W1)" = "$(get "$name" P1)" ] && pass "$name: W1 = P1" || fail "$name: W1 and P1 differ"
  [ "$(get "$name" W1)" = "$(get "$name" W2)" ] && pass "$name: W1 = W2" || fail "$name: W1 and W2 differ"
  [ "$(get "$name" A1)" = "$(get "$name" A2)" ] && pass "$name: A1 = A2" || fail "$name: A1 and A2 differ"
}

# expect_unchanged NAME WANT_COUNT: the flag is in every line WANT_COUNT
# times, and W1 = P1 = W2.
expect_unchanged() {
  local name=$1 want=$2 key line
  for key in W1 A1 P1 W2 A2; do
    line=$(get "$name" "$key")
    if [ -z "$line" ]; then
      fail "$name: $key is empty"
    elif [ "$(count "$line")" != "$want" ]; then
      fail "$name: $key has the flag $(count "$line") times, want $want"
    else
      pass "$name: $key has the flag $want times"
    fi
  done
  [ "$(get "$name" W1)" = "$(get "$name" P1)" ] && pass "$name: W1 = P1" || fail "$name: W1 and P1 differ"
  [ "$(get "$name" W1)" = "$(get "$name" W2)" ] && pass "$name: W1 = W2" || fail "$name: W1 and W2 differ"
  [ "$(get "$name" A1)" = "$(get "$name" A2)" ] && pass "$name: A1 = A2" || fail "$name: A1 and A2 differ"
}

# expect_contains NAME KEY TEXT
expect_contains() {
  local line
  line=$(get "$1" "$2")
  case "$line" in
    *"$3"*) pass "$1: $2 has '$3'" ;;
    *) fail "$1: $2 does not have '$3'" ;;
  esac
}

# --- cases ------------------------------------------------------------------------
# 1. The main browser process: the flag is added once, to W and A.
run main "$D/a/steamwebhelper.exe" --foo "a b" "ümlaut"
expect_proxy main 1
expect_added main
expect_contains main W1 '--foo "a b" ümlaut'

# 2. The same again (a second start): still exactly once.
run main-again "$D/a/steamwebhelper.exe" --foo "a b" "ümlaut"
expect_proxy main-again 1
expect_added main-again
[ "$(get main W1)" = "$(get main-again W1)" ] && pass "main-again: same line as main" || fail "main-again: line differs from main"

# 3. Case does not matter, and the path has a space.
run upper "$D/b c/SteamWebHelper.EXE" --bar
expect_proxy upper 1
expect_added upper

# 4. A child process (--type=renderer): unchanged.
run renderer "$D/a/steamwebhelper.exe" --type=renderer --foo
expect_proxy renderer 1
expect_unchanged renderer 0
expect_contains renderer W1 '--type=renderer --foo'

# 5. The flag is already there: not added again.
run has-flag "$D/a/steamwebhelper.exe" "$FLAG" --foo
expect_proxy has-flag 1
expect_unchanged has-flag 1

# 6. Another program with the proxy loaded: unchanged.
run other "$D/ü/other.exe" --foo
expect_proxy other 1
expect_unchanged other 0

# 7. A name that only ends with steamwebhelper.exe: unchanged.
run not-exact "$D/a/notsteamwebhelper.exe" --foo
expect_proxy not-exact 1
expect_unchanged not-exact 0

# 8. A program without the override keeps Wine's builtin winmm.
run plain "$D/a/plain.exe" --foo
expect_proxy plain 0
expect_unchanged plain 0

# 9. The A line of the main case is Wine's own ANSI line plus the flag:
#    same arguments (with the umlaut) as a run without the proxy.
run plain-args "$D/a/plain.exe" --foo "a b" "ümlaut"
expect_proxy plain-args 0
expect_unchanged plain-args 0
for key in A1 W1; do
  main_args=$(args_of "$(get main "$key")")
  plain_args=$(args_of "$(get plain-args "$key")")
  if [ "${main_args%" $FLAG"}" = "$plain_args" ]; then
    pass "main: $key without the flag = $key of plain-args (program name left out)"
  else
    fail "main: $key without the flag differs from plain-args: '${main_args%" $FLAG"}' vs '$plain_args'"
  fi
done

echo
if [ "$FAILS" -ne 0 ]; then
  echo "Wine messages (stderr) of each case:"
  for f in "$OUTDIR"/*.err; do
    [ -s "$f" ] || continue
    echo "--- $(basename "$f")"
    head -40 "$f"
  done
  echo
  echo "TESTS FAILED: $FAILS failed checks in $CASES cases"
  exit 1
fi
echo "TESTS OK: $CASES cases"
