// tfc_upnp.c: the host asks the router to forward port 5069 (TCP + UDP) to this PC while it hosts (UPnP), so
// an address join also works from outside the local network without a manual port forward (proxy v18).
// #included by tfc_session.c. Uses Windows' own UPnP NAT object (natupnp.h); it can take a few seconds, so it
// runs on its own thread. Static mappings stay on the router until removed: Leave removes them, and a marker
// file (Saved Games\...\tfcoop_upnp.txt) makes the next start remove them if the game was closed while hosting.
// Setting "upnp": "on" / "off" (tp_coop.json, Settings page, host). v40: off by default (an open port 5069 lets anyone
// try to join; the code and Steam invites need none).

#include <natupnp.h>
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "uuid.lib")

static volatile LONG g_upnpState;    // 0 off, 1 working, 2 port open, 3 couldn't
static volatile LONG g_upnpFail;     // v21, with state 3: 1 no router answered, 2 the router refused the forward
static char g_upnpExt[64];           // the router's public address, when it says
static volatile LONG g_upnpBusy;
static volatile LONG g_upnpWant;     // what the session wants now: 1 forwarded, 0 not (the worker follows changes)

static void UpnpMarker(char *out, size_t n) { _snprintf_s(out, n, _TRUNCATE, "%s\\tfcoop_upnp.txt", g_savedGames); }

static void OutboundIp(char *out, size_t n)   // the address this PC uses towards the internet (no packet is sent)
{
    out[0] = 0;
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    struct sockaddr_in a = {0}; int al = sizeof a;
    a.sin_family = AF_INET; a.sin_port = htons(53); inet_pton(AF_INET, "8.8.8.8", &a.sin_addr);
    if (s != INVALID_SOCKET && connect(s, (struct sockaddr *)&a, sizeof a) == 0 && getsockname(s, (struct sockaddr *)&a, &al) == 0)
        inet_ntop(AF_INET, &a.sin_addr, out, n);
    if (s != INVALID_SOCKET) closesocket(s);
}

static void UpnpDo(int open);
static DWORD WINAPI UpnpWorker(LPVOID param)
{
    (void)param;
    for (;;) {
        int want = (int)g_upnpWant;
        UpnpDo(want);
        SesLock(); S.dirty = 1; SesUnlock();
        if ((int)g_upnpWant != want) continue;   // Leave during a slow open (or Host during a close): do the newer one
        InterlockedExchange(&g_upnpBusy, 0);
        // a change that came in after the check above and found us still busy
        if ((int)g_upnpWant == want || InterlockedCompareExchange(&g_upnpBusy, 1, 0) != 0) break;
    }
    return 0;
}

static void UpnpDo(int open)
{
    CoInitializeEx(NULL, COINIT_MULTITHREADED);
    IUPnPNAT *nat = NULL; IStaticPortMappingCollection *col = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_UPnPNAT, NULL, CLSCTX_INPROC_SERVER, &IID_IUPnPNAT, (void **)&nat);
    if (SUCCEEDED(hr) && nat) hr = nat->lpVtbl->get_StaticPortMappingCollection(nat, &col);
    char marker[MAX_PATH]; UpnpMarker(marker, sizeof marker);
    if (FAILED(hr) || !col) {
        Log("upnp: no UPnP router answered (hr %08lX)", (unsigned long)hr);
        if (open) { InterlockedExchange(&g_upnpFail, 1); InterlockedExchange(&g_upnpState, 3); }
    } else if (open) {
        char ip[64]; wchar_t wip[64] = L"";
        OutboundIp(ip, sizeof ip);
        if (ip[0] && MultiByteToWideChar(CP_ACP, 0, ip, -1, wip, 64) <= 0) { Log("upnp: ERROR this PC's address %s didn't convert (%lu)", ip, GetLastError()); ip[0] = 0; }
        int ok = ip[0] != 0, any = 0;
        for (int i = 0; i < 2 && ok; i++) {
            BSTR proto = SysAllocString(i ? L"UDP" : L"TCP"), client = SysAllocString(wip), desc = SysAllocString(L"Taffer's Co-op (Thief)");
            IStaticPortMapping *m = NULL;
            hr = col->lpVtbl->Add(col, TFC_PORT, proto, TFC_PORT, client, VARIANT_TRUE, desc, &m);
            if (FAILED(hr) || !m) { ok = 0; Log("upnp: ERROR the router refused %s %d (hr %08lX)", i ? "UDP" : "TCP", TFC_PORT, (unsigned long)hr); }
            else {
                // v19: the marker as soon as anything is forwarded (TCP mapped + UDP refused left TCP open for good)
                if (!any++) WriteWholeFile(marker, "5069\r\n", 6);
                BSTR ext = NULL;
                if (SUCCEEDED(m->lpVtbl->get_ExternalIPAddress(m, &ext)) && ext) {
                    // v40: checked and cut: a 64+ character answer from the router ended the game (strcpy_s)
                    char e[64] = "";
                    if (WideCharToMultiByte(CP_ACP, 0, ext, -1, e, sizeof e, NULL, NULL) <= 0) { Log("upnp: ERROR the router's public address didn't convert (%lu)", GetLastError()); e[0] = 0; }
                    e[sizeof e - 1] = 0; CleanText(e);
                    SesLock(); strncpy_s(g_upnpExt, sizeof g_upnpExt, e, _TRUNCATE); S.dirty = 1; SesUnlock();
                    SysFreeString(ext);
                }
                m->lpVtbl->Release(m);
            }
            SysFreeString(proto); SysFreeString(client); SysFreeString(desc);
        }
        InterlockedExchange(&g_upnpFail, ok ? 0 : ip[0] ? 2 : 1);
        InterlockedExchange(&g_upnpState, ok ? 2 : 3);
        Log("upnp: port %d %s (this PC %s, public address %s)", TFC_PORT, ok ? "forwarded" : "not forwarded", ip, g_upnpExt[0] ? g_upnpExt : "unknown");
    } else {
        for (int i = 0; i < 2; i++) {
            BSTR proto = SysAllocString(i ? L"UDP" : L"TCP");
            IStaticPortMapping *m = NULL;
            // only our own mapping: another program's forward of the same port stays
            if (SUCCEEDED(col->lpVtbl->get_Item(col, TFC_PORT, proto, &m)) && m) {
                BSTR d = NULL;
                int ours = SUCCEEDED(m->lpVtbl->get_Description(m, &d)) && d && wcscmp(d, L"Taffer's Co-op (Thief)") == 0;
                if (d) SysFreeString(d);
                m->lpVtbl->Release(m);
                if (ours) { hr = col->lpVtbl->Remove(col, TFC_PORT, proto); Log("upnp: removed %s %d (hr %08lX)", i ? "UDP" : "TCP", TFC_PORT, (unsigned long)hr); }
            }
            SysFreeString(proto);
        }
        DeleteFileA(marker);
    }
    if (col) col->lpVtbl->Release(col);
    if (nat) nat->lpVtbl->Release(nat);
    CoUninitialize();
}

static void UpnpRun(int open)   // session thread
{
    InterlockedExchange(&g_upnpWant, open);
    if (open) { InterlockedExchange(&g_upnpState, 1); SesLock(); g_upnpExt[0] = 0; SesUnlock(); }
    else InterlockedExchange(&g_upnpState, 0);
    if (InterlockedCompareExchange(&g_upnpBusy, 1, 0) != 0) return;   // the running worker picks up the change
    HANDLE h = CreateThread(NULL, 0, UpnpWorker, NULL, 0, NULL);
    if (h) CloseHandle(h); else InterlockedExchange(&g_upnpBusy, 0);
}

static void UpnpStartupCleanup(void)   // a forward left by a game that was closed while hosting
{
    char marker[MAX_PATH]; UpnpMarker(marker, sizeof marker);
    if (GetFileAttributesA(marker) != INVALID_FILE_ATTRIBUTES) { Log("upnp: an earlier session's forward is still listed - removing it"); UpnpRun(0); }
}
