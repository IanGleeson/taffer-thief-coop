// Offline test of tfc_sigs.c: maps an exe (or miss05 DLL) as an image and resolves every pattern.
//   test_sigs.exe <file> <mod 0|1> [expected list: sigs.txt for the build the patterns were made from] [off]
//   off (v41): compare only the structure offsets (OFF_*, kind 3) with the list - for a build whose addresses moved
#include <windows.h>
#include <stdio.h>
#include <string.h>
static void Log(const char *fmt, ...) { va_list a; va_start(a, fmt); vprintf(fmt, a); va_end(a); printf("\n"); }
#include "../tfc_sigs.h"
#include "../tfc_sigs.c"
int main(int argc, char **argv)
{
    HMODULE h = LoadLibraryExA(argv[1], NULL, LOAD_LIBRARY_AS_IMAGE_RESOURCE);
    if (!h) { printf("load failed %lu\n", GetLastError()); return 2; }
    unsigned char *base = (unsigned char *)((ULONG_PTR)h & ~(ULONG_PTR)3);
    int mod = atoi(argv[2]);
    DWORD t0 = GetTickCount();
    int miss = SigResolve(base, mod);
    printf("missing %d, %lu ms\n", miss, GetTickCount() - t0);
    if (mod == 0) printf("fixed distances: %s\n", SigRelationsOk() ? "ok" : "WRONG");
    int bad = 0;
    int offOnly = argc > 4 && !strcmp(argv[4], "off");
    if (argc > 3) {   // compare with the old addresses
        FILE *f = fopen(argv[3], "r"); char line[512];
        while (f && fgets(line, sizeof line, f)) {
            char name[128]; unsigned v; char m[16] = "exe";
            if (line[0] == '#' || sscanf(line, "%127s %x %15s", name, &v, m) < 2) continue;
            for (int i = 0; i < SIG_COUNT; i++) if (!strcmp(g_sigDefs[i].name, name) && g_sigDefs[i].mod == mod && (!offOnly || g_sigDefs[i].kind == 3))
                if (g_rva[i] != v) { printf("WRONG %s: %X, expected %X\n", name, g_rva[i], v); bad++; }
        }
        printf("compared with %s: %d wrong\n", argv[3], bad);
    } else {
        for (int i = 0; i < SIG_COUNT; i++) if (g_sigDefs[i].mod == mod && g_rva[i] != g_sigDefs[i].hint) { printf("NOT HINT %s\n", g_sigDefs[i].name); bad++; }
        printf("%d differ from the hints\n", bad);
    }
    return miss || bad;
}
