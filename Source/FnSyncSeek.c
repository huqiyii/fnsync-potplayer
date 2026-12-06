#define WIN32_LEAN_AND_MEAN
#include <windows.h>

static const UINT POTPLAYER_MESSAGE = WM_USER;
static const WPARAM SET_PLAYBACK_POSITION = 0x5005;

__declspec(dllexport) int FnSyncSeekMs(int position_ms)
{
    const wchar_t *classes[] = {L"PotPlayer64", L"PotPlayer"};
    const DWORD own_process = GetCurrentProcessId();
    HWND target = NULL;
    unsigned int index;

    if (position_ms < 0) {
        return 0;
    }
    for (index = 0; index < sizeof(classes) / sizeof(classes[0]); ++index) {
        HWND candidate = NULL;
        while ((candidate = FindWindowExW(NULL, candidate, classes[index], NULL)) != NULL) {
            DWORD process = 0;
            GetWindowThreadProcessId(candidate, &process);
            if (process != own_process) {
                continue;
            }
            if (target != NULL && target != candidate) {
                return 0;
            }
            target = candidate;
        }
    }
    if (target == NULL) {
        return 0;
    }
    return PostMessageW(target, POTPLAYER_MESSAGE, SET_PLAYBACK_POSITION, position_ms) != 0;
}
