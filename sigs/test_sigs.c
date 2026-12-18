// Offline test of the address tables (v53: the engine's, tfe_sigs.h, and co-op's, tfc_sigs.h): maps an exe (or miss05
// DLL) as an image and resolves every pattern of both.
//   test_sigs.exe <file> <mod 0|1> [expected list: sigs.txt for the build the patterns were made from] [off]
//   off (v41): compare only the structure offsets (OFF_*, kind 3) with the list - for a build whose addresses moved
#include <windows.h>
#include <stdio.h>
#include <string.h>
static void Log(const char *fmt, ...) { va_list a; va_start(a, fmt); vprintf(fmt, a); va_end(a); printf("\n"); }
#include "../tfc_sigs.h"
#include "../engine/tfe_sigs.h"
#include "../engine/tfe_sigs.c"
#include "../tfc_sigs.c"
static int Check(const char *what, const SigDef *defs, int n, const unsigned *rva, int mod, const char *list, int offOnly)
{
    int bad = 0;
    if (list) {   // compare with the old addresses
        FILE *f = fopen(list, "r"); char line[512];
        if (!f) { printf("%s: can't open %s\n", what, list); return 1; }
        while (fgets(line, sizeof line, f)) {
            char name[128]; unsigned v; char m[16] = "exe";
            if (line[0] == '#' || sscanf(line, "%127s %x %15s", name, &v, m) < 2) continue;
            for (int i = 0; i < n; i++) if (!strcmp(defs[i].name, name) && defs[i].mod == mod && (!offOnly || defs[i].kind == 3))
                if (rva[i] != v) { printf("WRONG %s: %X, expected %X\n", name, rva[i], v); bad++; }
        }
        fclose(f);
    } else {
        for (int i = 0; i < n; i++) if (defs[i].mod == mod && rva[i] != defs[i].hint) { printf("NOT HINT %s\n", defs[i].name); bad++; }
    }
    printf("%s: %d differ\n", what, bad);
    return bad;
}
int main(int argc, char **argv)
{
    HMODULE h = LoadLibraryExA(argv[1], NULL, LOAD_LIBRARY_AS_IMAGE_RESOURCE);
    if (!h) { printf("load failed %lu\n", GetLastError()); return 2; }
    unsigned char *base = (unsigned char *)((ULONG_PTR)h & ~(ULONG_PTR)3);
    int mod = atoi(argv[2]);
    DWORD t0 = GetTickCount();
    int miss = mod == 0 ? SigResolveTable(&g_tfeSigTable, base, 0) : 0;
    miss += SigResolve(base, mod);
    printf("missing %d, %lu ms\n", miss, GetTickCount() - t0);
    if (mod == 0) printf("fixed distances: %s, co-op's engine entries: %s\n", SigRelationsOk() ? "ok" : "WRONG", CoopEngineSigsOk() ? "ok" : "MISSING");
    int offOnly = argc > 4 && !strcmp(argv[4], "off");
    const char *list = argc > 3 ? argv[3] : NULL;   // co-op's sigs\sigs.txt; the engine's is engine\sigs\tfe_sigs.txt beside it
    char elist[MAX_PATH] = "";
    if (list) {
        strcpy_s(elist, sizeof elist, list);
        char *s = strrchr(elist, '\\'); char *s2 = strrchr(elist, '/'); if (s2 > s) s = s2;
        size_t at = s ? (size_t)(s + 1 - elist) : 0;
        strcpy_s(elist + at, sizeof elist - at, "..\\engine\\sigs\\tfe_sigs.txt");
    }
    int bad = Check("co-op", g_sigDefs, SIG_COUNT, g_rva, mod, list, offOnly);
    if (mod == 0) bad += Check("engine", g_tfeSigDefs, TFE_SIG_COUNT, g_tfeSigRva, 0, list ? elist : NULL, offOnly);
    return miss || bad;
}
