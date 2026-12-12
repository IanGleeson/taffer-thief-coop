#!/bin/bash
# Headless Ghidra helper for the co-op research (Git Bash).
#   gh.sh import <exe> [names.txt]          import + full auto-analysis (slow, run once per exe)
#   gh.sh dec <program> <outfile> <rva|name>...   decompile functions to a text file
#   gh.sh xref <program> <outfile> <rva|name>...   list references to addresses
#   gh.sh strs <program> <outfile> <substring>...  strings containing text + their users
#   gh.sh vt <program> <outfile> <class>...   dump RTTI vftables
#   gh.sh names <program> <names.txt>       (re)apply names from a names file
#   gh.sh insns <program> <outfile> <count> <rva|name>...   first instructions + bytes (for detours)
# <program> is the exe file name as imported, e.g. Thief1Remastered.exe
# Project: C:\Users\Ian_G\tools\ghidra_proj\tfcoop (one project, one program per exe; one run at a time).
set -e
TOOLS=/c/Users/Ian_G/tools
export JAVA_HOME=$(cygpath -w "$(ls -d $TOOLS/jdk-25*)")
export PATH="$(cygpath -u "$JAVA_HOME")/bin:$PATH"
HEADLESS=$(cygpath -w $TOOLS/ghidra_12.2_PUBLIC/support/analyzeHeadless.bat)
PROJ=$(cygpath -w "${GH_PROJ:-$TOOLS/ghidra_proj}")   # set GH_PROJ to use a copy (one headless run per project at a time)
SCRIPTS=$(cygpath -w "$(cd "$(dirname "$0")" && pwd)")
mkdir -p "$(cygpath -u "$PROJ")"
run() { cmd //c "$HEADLESS" "$PROJ" tfcoop "$@" -scriptPath "$SCRIPTS" 2>&1 | grep -v -E "^\s*$|INFO  (Using|Loading|Searching|Packed|Reading|ClassSearcher)" ; }
case "$1" in
  import)
    post=(); [ -n "$3" ] && post=(-postScript ApplyNames.java "$(cygpath -w "$3")")
    run -import "$(cygpath -w "$2")" -analysisTimeoutPerFile 14400 "${post[@]}" ;;
  dec)
    prog=$2; out=$(cygpath -w "$3"); shift 3
    run -process "$prog" -noanalysis -postScript Decompile.java "$out" "$@" ;;
  xref)
    prog=$2; out=$(cygpath -w "$3"); shift 3
    run -process "$prog" -noanalysis -postScript Xrefs.java "$out" "$@" ;;
  strs)
    prog=$2; out=$(cygpath -w "$3"); shift 3
    run -process "$prog" -noanalysis -postScript StrRefs.java "$out" "$@" ;;
  vt)
    prog=$2; out=$(cygpath -w "$3"); shift 3
    run -process "$prog" -noanalysis -postScript VTable.java "$out" "$@" ;;
  insns)
    prog=$2; out=$(cygpath -w "$3"); shift 3
    run -process "$prog" -noanalysis -postScript Insns.java "$out" "$@" ;;
  names)
    run -process "$2" -noanalysis -postScript ApplyNames.java "$(cygpath -w "$3")" ;;
  *) sed -n '2,10p' "$0" ;;
esac
