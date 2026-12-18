// tfc_local.c: co-op's menu folder (v53: moved from tfe_fixes.c - only co-op uses it). #included by dxgi_proxy.c.

// --- the menu folder (v9, v46: out of co-op's start-up) ---------------------------------------------------------
// The engine mounts <game>\local only with -local; the jump past the mount (RVA_LOCAL_CHECK) becomes a nop. Only when
// the folder is there: the engine stops at start-up with an error dialog when it mounts a <game>\local that isn't
// (seen 2026-12-09 in a one-copy test without the menu files). DllMain only.
// Returns 1 mounted, 0 no folder (nothing patched), -1 not patched (address not found, or the bytes differ).
// RVA_LOCAL_CHECK: mount: je past the <game>\local mount when -local is absent
static const unsigned char LOCAL_OLD[6] = { 0x0F, 0x84, 0x7D, 0x01, 0x00, 0x00 }, LOCAL_NEW[6] = { 0x66, 0x0F, 0x1F, 0x44, 0x00, 0x00 };
static int MenuFolderMount(unsigned char *img)
{
    char dir[MAX_PATH];
    if (!g_gameDir[0]) return 0;
    _snprintf_s(dir, sizeof dir, _TRUNCATE, "%s\\local", g_gameDir);
    DWORD a = GetFileAttributesA(dir);
    if (a == INVALID_FILE_ATTRIBUTES || !(a & FILE_ATTRIBUTE_DIRECTORY)) return 0;
    if (!RVA_LOCAL_CHECK) { Log("ERROR start-up: the -local mount check wasn't found - the menu folder isn't mounted"); return -1; }
    return EarlyPatch(img + RVA_LOCAL_CHECK, LOCAL_OLD, LOCAL_NEW, sizeof LOCAL_OLD, "-local mount") ? 1 : -1;
}
