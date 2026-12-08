// Ashes 2 Access: speech bridge for Ashes of the Singularity II.
// Loaded as an XInput9_1_0.dll proxy from the game's bin folder (the copy the game ships there is 32-bit,
// so the 64-bit game would otherwise load the system one). Every XInput call goes on to the system DLL.
//
// Speech: the game's Lua (A2Access.lua) prints lines starting "A2A|"; they land in the game's Luau.log,
// which this DLL reads as it grows:
//   A2A|S|text  speak, interrupting        A2A|Q|text  speak after what is being said
//   A2A|L|text  write to our log only      A2A|M|menu / game   a menu is up, or the match has the keys
//   A2A|F|slider / other   what kind of control has the focus
// Keys: the game's own bindings drive the menus (arrows, Enter, Escape). The mod changes no key, with one
// exception: Enter is held back while a menu slider has the focus, because the game would set it to 0%.
#define NOMINMAX
#include <windows.h>
#include <sapi.h>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>

#define VERSION "0.1"

static HMODULE self;
static std::wstring dllDir, dataDir;

// ---------- logging ----------
static std::mutex logLock;
// The game starts itself twice: a first copy runs for a moment (the Steam check) and starts the real one.
// Lines are held in memory until this copy has a game window; only then is a new log begun, so the short
// first copy leaves no log (and does not push a real session out of the kept ones).
static bool logStarted = false;
static std::string logBuffer;
static void Log(const std::string& line) {
    std::lock_guard<std::mutex> guard(logLock);
    if (!logStarted) {
        SYSTEMTIME st; GetLocalTime(&st);
        char stamp[40]; sprintf_s(stamp, "%02u:%02u:%02u.%03u ", st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);
        if (logBuffer.size() < (1 << 20)) logBuffer += stamp + line + "\r\n";
        return;
    }
    HANDLE f = CreateFileW((dataDir + L"a2access.log").c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    SYSTEMTIME st; GetLocalTime(&st);
    char stamp[40]; sprintf_s(stamp, "%02u:%02u:%02u.%03u ", st.wHour, st.wMinute, st.wSecond, st.wMilliseconds);
    std::string s = stamp + line + "\r\n"; DWORD w; WriteFile(f, s.data(), (DWORD)s.size(), &w, nullptr); CloseHandle(f);
}
static std::string Fmt(const char* f, ...) {
    char b[2048]; va_list a; va_start(a, f); _vsnprintf_s(b, sizeof b, _TRUNCATE, f, a); va_end(a); return b;
}
// Each game session gets a fresh a2access.log; the twenty before it are kept as a2access-previous.log
// (the last one), a2access-previous2.log ... a2access-previous20.log (enough that test runs do not push out a real session).
static void RotateLogs() {
    auto name = [](int i) { return dataDir + (i == 0 ? std::wstring(L"a2access.log") : i == 1 ? std::wstring(L"a2access-previous.log")
                                                    : L"a2access-previous" + std::to_wstring(i) + L".log"); };
    for (int i = 19; i >= 0; i--) MoveFileExW(name(i).c_str(), name(i + 1).c_str(), MOVEFILE_REPLACE_EXISTING);
}
static std::wstring Wide(const std::string& s) {
    if (s.empty()) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w(n, L'\0'); MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), &w[0], n); return w;
}
static std::string Utf8(const wchar_t* s) {
    int n = WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return std::string();
    std::string u(n - 1, '\0'); WideCharToMultiByte(CP_UTF8, 0, s, -1, &u[0], n, nullptr, nullptr); return u;
}

// ---------- speech ----------
static std::mutex speechLock;
static HANDLE speechWake;
static std::wstring pendingSpeech;
static bool pendingInterrupt;
static void Speak(const std::string& utf8, bool interrupt) {
    if (utf8.empty()) return;
    { std::lock_guard<std::mutex> guard(speechLock);
      if (interrupt) { pendingSpeech = Wide(utf8); pendingInterrupt = true; }
      else if (pendingSpeech.empty()) pendingSpeech = Wide(utf8);
      else pendingSpeech += L", " + Wide(utf8); }
    SetEvent(speechWake);
}
static DWORD WINAPI SpeechWorker(void*) {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    HMODULE nvda = LoadLibraryW((dllDir + L"nvdaControllerClient.dll").c_str());
    using SpeakFn = long(WINAPI*)(const wchar_t*); using VoidFn = long(WINAPI*)();
    auto speak = nvda ? (SpeakFn)GetProcAddress(nvda, "nvdaController_speakText") : nullptr;
    auto cancel = nvda ? (VoidFn)GetProcAddress(nvda, "nvdaController_cancelSpeech") : nullptr;
    auto running = nvda ? (VoidFn)GetProcAddress(nvda, "nvdaController_testIfRunning") : nullptr;
    ISpVoice* voice = nullptr;
    CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL, IID_ISpVoice, (void**)&voice);
    Log(speak ? "NVDA client loaded" : "NVDA client missing, SAPI only");
    for (;;) {
        WaitForSingleObject(speechWake, INFINITE);
        std::wstring text; bool interrupt;
        { std::lock_guard<std::mutex> guard(speechLock); text.swap(pendingSpeech); interrupt = pendingInterrupt; pendingInterrupt = false; }
        if (text.empty()) continue;
        // "SPOKEN! text" interrupted what was being said, "SPOKEN text" was queued after it. A note follows
        // when NVDA did not take it: "(SAPI: NVDA not running)", "(SAPI: NVDA error 1717)", "(NOT SPOKEN ...)".
        std::string line = std::string("SPOKEN") + (interrupt ? "! " : " ") + Utf8(text.c_str());
        std::string why;
        if (speak) {
            long r = running ? running() : 0;
            if (r == 0) {
                if (interrupt && cancel) cancel();
                long s = speak(text.c_str());
                if (s == 0) { Log(line); continue; }
                why = Fmt("NVDA error %ld", s);
            } else why = "NVDA not running";
        } else why = "no NVDA client";
        HRESULT hr = voice ? voice->Speak(text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML | (interrupt ? SPF_PURGEBEFORESPEAK : 0), nullptr) : E_FAIL;
        Log(line + (SUCCEEDED(hr) ? " (SAPI: " + why + ")" : Fmt(" (NOT SPOKEN: %s, SAPI error 0x%08X)", why.c_str(), (unsigned)hr)));
    }
}

// ---------- XInput pass-through ----------
// The game imports XInputGetState only; every call goes on to the system's XInput9_1_0.dll unchanged.
static std::atomic<bool> menuMode{ true };
static std::atomic<bool> focusSlider{ false };   // Lua says a menu slider has the focus: Enter would set it to 0%
static void Speak(const std::string& utf8, bool interrupt);

static HMODULE realXInput;
static FARPROC RealXInput(const char* name) {
    if (!realXInput) {
        wchar_t path[MAX_PATH]; GetSystemDirectoryW(path, MAX_PATH); lstrcatW(path, L"\\XInput9_1_0.dll");
        realXInput = LoadLibraryW(path);
    }
    return realXInput ? GetProcAddress(realXInput, name) : nullptr;
}
extern "C" {
DWORD WINAPI XInputGetState(DWORD i, void* s) { auto f = (DWORD(WINAPI*)(DWORD, void*))RealXInput("XInputGetState"); return f ? f(i, s) : ERROR_DEVICE_NOT_CONNECTED; }
DWORD WINAPI XInputSetState(DWORD i, void* v) { auto f = (DWORD(WINAPI*)(DWORD, void*))RealXInput("XInputSetState"); return f ? f(i, v) : ERROR_DEVICE_NOT_CONNECTED; }
DWORD WINAPI XInputGetCapabilities(DWORD i, DWORD fl, void* c) { auto f = (DWORD(WINAPI*)(DWORD, DWORD, void*))RealXInput("XInputGetCapabilities"); return f ? f(i, fl, c) : ERROR_DEVICE_NOT_CONNECTED; }
DWORD WINAPI XInputGetDSoundAudioDeviceGuids(DWORD i, GUID* a, GUID* b) { auto f = (DWORD(WINAPI*)(DWORD, GUID*, GUID*))RealXInput("XInputGetDSoundAudioDeviceGuids"); return f ? f(i, a, b) : ERROR_DEVICE_NOT_CONNECTED; }
}

// ---------- the game's keyboard hook ----------
// The game reads the keyboard through a hook it installs itself (SetWindowsHookExA), and its own bindings
// already drive the menus with the arrows, Enter and Escape. The mod leaves every key alone except one:
// Enter while a menu slider has the focus, which the game turns into a click that sets the slider to 0%.
static HOOKPROC gameKeyProc; static int gameKeyHookType = -1;
static bool BlockKey(DWORD vk, bool down, bool repeat) {
    if (vk != VK_RETURN || !menuMode || !focusSlider) return false;
    if (down && !repeat) Speak("Use left and right arrows to change", true);
    return true;
}
static LRESULT CALLBACK KeyProcWrapper(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION) {
        if (gameKeyHookType == WH_KEYBOARD_LL) {
            auto k = (KBDLLHOOKSTRUCT*)lp;
            bool down = wp == WM_KEYDOWN || wp == WM_SYSKEYDOWN;
            static bool wasDown[256];
            bool repeat = k->vkCode < 256 && down && wasDown[k->vkCode];
            if (k->vkCode < 256) wasDown[k->vkCode] = down;
            if (BlockKey(k->vkCode, down, repeat)) return 1;
        } else if (gameKeyHookType == WH_KEYBOARD) {
            bool down = !(lp & (1u << 31)), repeat = down && (lp & (1 << 30));
            if (BlockKey((DWORD)wp, down, repeat)) return 1;
        }
    }
    return gameKeyProc ? gameKeyProc(code, wp, lp) : CallNextHookEx(nullptr, code, wp, lp);
}
using SetHookFn = HHOOK(WINAPI*)(int, HOOKPROC, HINSTANCE, DWORD);
static SetHookFn realSetWindowsHookExA;
static HHOOK WINAPI HookSetWindowsHookExA(int type, HOOKPROC proc, HINSTANCE mod, DWORD thread) {
    Log(Fmt("Game installs hook type %d on thread %u", type, thread));
    if ((type == WH_KEYBOARD_LL || type == WH_KEYBOARD) && proc && !gameKeyProc) {
        gameKeyProc = proc; gameKeyHookType = type;
        return realSetWindowsHookExA(type, KeyProcWrapper, mod, thread);
    }
    return realSetWindowsHookExA(type, proc, mod, thread);
}

// ---------- mouse ----------
// The game's main window: the largest visible top-level window of this process.
static HWND GameWindow() {
    struct Find { DWORD pid; HWND best; LONG area; } f{ GetCurrentProcessId(), nullptr, 0 };
    EnumWindows([](HWND h, LPARAM lp) -> BOOL {
        auto f = (Find*)lp; DWORD p; GetWindowThreadProcessId(h, &p);
        if (p != f->pid || !IsWindowVisible(h) || GetWindow(h, GW_OWNER)) return TRUE;
        RECT r; GetClientRect(h, &r); LONG a = r.right * r.bottom;
        if (a > f->area) { f->area = a; f->best = h; }
        return TRUE; }, (LPARAM)&f);
    return f.best;
}
// Put the mouse exactly at the centre of the game's client area (where the camera looks), as a real
// mouse move so the game sees it.
static void CenterMouse() {
    HWND w = GameWindow();
    if (!w) { Log("CenterMouse: no game window"); return; }
    RECT r; GetClientRect(w, &r);
    POINT p{ (r.right - r.left) / 2, (r.bottom - r.top) / 2 }; ClientToScreen(w, &p);
    int vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
    int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN), vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
    INPUT in{}; in.type = INPUT_MOUSE;
    in.mi.dx = (LONG)(((LONGLONG)(p.x - vx) * 65535 + (vw - 1) / 2) / (vw - 1));
    in.mi.dy = (LONG)(((LONGLONG)(p.y - vy) * 65535 + (vh - 1) / 2) / (vh - 1));
    in.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
    UINT sent = SendInput(1, &in, sizeof in);
    BOOL set = SetCursorPos(p.x, p.y);
    POINT now; GetCursorPos(&now);
    Log(Fmt("MOUSE centred: wanted %d,%d, now %d,%d (game window %dx%d)%s", p.x, p.y, now.x, now.y, (int)r.right, (int)r.bottom,
            (sent == 1 && set && now.x == p.x && now.y == p.y) ? "" : " FAILED"));
}

// ---------- F2 relay ----------
// The game swallows F1 and F2 before its scripts see them. While the game window is in front, F2 is
// taken here and handed on as F11, which reaches the mod's key handler (it reads the resources).
static HHOOK llHook;
static bool GameInFront() {
    HWND f = GetForegroundWindow(); DWORD pid = 0;
    if (f) GetWindowThreadProcessId(f, &pid);
    return pid == GetCurrentProcessId();
}
// Every key pressed while the game is in front goes to the log: "KEY Ctrl+End", "KEY Up (held 1.4 s)" when
// a key was held down for a while, "(sent by a program)" for injected keys (the mod's F11, test scripts).
static std::string KeyName(const KBDLLHOOKSTRUCT* k) {
    wchar_t name[64] = L"";
    LONG lp = (LONG)(k->scanCode << 16) | ((k->flags & LLKHF_EXTENDED) ? (1 << 24) : 0);
    if (!GetKeyNameTextW(lp, name, 64) || !name[0]) return Fmt("VK 0x%02X", (unsigned)k->vkCode);
    return Utf8(name);
}
static bool IsModifier(DWORD vk) {
    return vk == VK_SHIFT || vk == VK_LSHIFT || vk == VK_RSHIFT || vk == VK_CONTROL || vk == VK_LCONTROL || vk == VK_RCONTROL
        || vk == VK_MENU || vk == VK_LMENU || vk == VK_RMENU || vk == VK_LWIN || vk == VK_RWIN;
}
static void LogKey(WPARAM wp, const KBDLLHOOKSTRUCT* k) {
    static DWORD downAt[256];
    if (k->vkCode >= 256) return;
    bool down = wp == WM_KEYDOWN || wp == WM_SYSKEYDOWN;
    bool injected = (k->flags & LLKHF_INJECTED) != 0;
    if (down) {
        if (downAt[k->vkCode]) return;                    // auto-repeat
        downAt[k->vkCode] = k->time ? k->time : 1;
        std::string mods;
        if (!IsModifier(k->vkCode)) {
            if (GetAsyncKeyState(VK_CONTROL) & 0x8000) mods += "Ctrl+";
            if (GetAsyncKeyState(VK_SHIFT) & 0x8000) mods += "Shift+";
            if (GetAsyncKeyState(VK_MENU) & 0x8000) mods += "Alt+";
        }
        Log("KEY " + mods + KeyName(k) + (injected ? " (sent by a program)" : ""));
    } else {
        DWORD held = downAt[k->vkCode] ? k->time - downAt[k->vkCode] : 0;
        downAt[k->vkCode] = 0;
        if (held >= 700) Log(Fmt("KEY %s released (held %.1f s)", KeyName(k).c_str(), held / 1000.0));
    }
}
static LRESULT CALLBACK LowLevelKeys(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION) {
        auto k = (KBDLLHOOKSTRUCT*)lp;
        if (GameInFront()) LogKey(wp, k);
        if (k->vkCode == VK_F2 && GameInFront()) {
            if (wp == WM_KEYDOWN || wp == WM_SYSKEYDOWN) {
                INPUT in[2] = {}; in[0].type = in[1].type = INPUT_KEYBOARD;
                in[0].ki.wVk = in[1].ki.wVk = VK_F11;
                in[0].ki.wScan = in[1].ki.wScan = (WORD)MapVirtualKeyW(VK_F11, MAPVK_VK_TO_VSC);
                in[1].ki.dwFlags = KEYEVENTF_KEYUP;
                SendInput(2, in, sizeof(INPUT));
            }
            return 1;   // the game never sees F2
        }
    }
    return CallNextHookEx(llHook, code, wp, lp);
}
// Mouse buttons and the wheel while the game is in front: "MOUSE right click at 960,540 (centre of the
// game window)" so a failed order can be matched with where the mouse was.
static HHOOK mouseHook;
static LRESULT CALLBACK LowLevelMouse(int code, WPARAM wp, LPARAM lp) {
    if (code == HC_ACTION && wp != WM_MOUSEMOVE && GameInFront()) {
        auto m = (MSLLHOOKSTRUCT*)lp;
        const char* what = nullptr;
        switch (wp) {
        case WM_LBUTTONDOWN: what = "left click"; break;
        case WM_RBUTTONDOWN: what = "right click"; break;
        case WM_MBUTTONDOWN: what = "middle click"; break;
        case WM_XBUTTONDOWN: what = "side button"; break;
        case WM_MOUSEWHEEL: what = (short)HIWORD(m->mouseData) > 0 ? "wheel up" : "wheel down"; break;
        }
        if (what) {
            std::string where;
            if (HWND w = GameWindow()) {
                POINT c = m->pt; ScreenToClient(w, &c); RECT r; GetClientRect(w, &r);
                bool centre = abs(c.x - r.right / 2) <= 2 && abs(c.y - r.bottom / 2) <= 2;
                where = Fmt(" (in game %d,%d%s)", (int)c.x, (int)c.y, centre ? ", the centre" : "");
            }
            Log(Fmt("MOUSE %s at %d,%d", what, (int)m->pt.x, (int)m->pt.y) + where + ((m->flags & LLMHF_INJECTED) ? " (sent by a program)" : ""));
        }
    }
    return CallNextHookEx(mouseHook, code, wp, lp);
}
static DWORD WINAPI KeyHookThread(void*) {
    llHook = SetWindowsHookExW(WH_KEYBOARD_LL, LowLevelKeys, self, 0);
    Log(llHook ? "Key logging and F2 relay on" : Fmt("Keyboard hook FAILED (error %u): no key log, no F2", GetLastError()));
    mouseHook = SetWindowsHookExW(WH_MOUSE_LL, LowLevelMouse, self, 0);
    Log(mouseHook ? "Mouse button logging on" : Fmt("Mouse hook FAILED (error %u)", GetLastError()));
    MSG m;
    while (GetMessageW(&m, nullptr, 0, 0) > 0) { TranslateMessage(&m); DispatchMessageW(&m); }
    return 0;
}

// ---------- Lua bridge ----------
static void HandleLuaLine(const std::string& s) {
    size_t p = 0;
    while ((p = s.find("A2A|", p)) != std::string::npos) {
        if (p + 6 > s.size() || s[p + 5] != '|') { p += 4; continue; }
        char cmd = s[p + 4];
        size_t start = p + 6, end = s.find_first_of("\r\n", start);
        std::string text = s.substr(start, end == std::string::npos ? std::string::npos : end - start);
        switch (cmd) {
        case 'S': Speak(text, true); break;
        case 'Q': Speak(text, false); break;
        case 'M': {
            bool menu = text == "menu";
            if (menu != menuMode) {
                menuMode = menu;
                if (!menu) focusSlider = false;   // back in the match: Enter is the game's again
                Log("MODE " + text);
            }
            break;
        }
        case 'F': focusSlider = text == "slider"; break;
        case 'C':
            if (text == "center") CenterMouse();
            else if (text == "click") {   // left click exactly where the camera looks
                Log("MOUSE mod clicks at the centre");
                CenterMouse(); Sleep(30);
                INPUT in[2] = {}; in[0].type = in[1].type = INPUT_MOUSE;
                in[0].mi.dwFlags = MOUSEEVENTF_LEFTDOWN; in[1].mi.dwFlags = MOUSEEVENTF_LEFTUP;
                SendInput(1, &in[0], sizeof(INPUT)); Sleep(40); SendInput(1, &in[1], sizeof(INPUT));
            }
            break;
        case 'L': Log("LUA " + text); break;
        default: Log(Fmt("UNKNOWN COMMAND %c: ", cmd) + text); break;
        }
        p = end == std::string::npos ? s.size() : end;
    }
}

static bool PatchImport(HMODULE mod, const char* dll, const char* fn, void* hook, void** orig) {
    auto base = (BYTE*)mod;
    auto nt = (IMAGE_NT_HEADERS*)(base + ((IMAGE_DOS_HEADER*)base)->e_lfanew);
    auto& dir = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    for (auto imp = (IMAGE_IMPORT_DESCRIPTOR*)(base + dir.VirtualAddress); imp->Name; imp++) {
        if (_stricmp((char*)(base + imp->Name), dll) != 0) continue;
        auto names = (IMAGE_THUNK_DATA*)(base + (imp->OriginalFirstThunk ? imp->OriginalFirstThunk : imp->FirstThunk));
        auto iat = (IMAGE_THUNK_DATA*)(base + imp->FirstThunk);
        for (; names->u1.AddressOfData; names++, iat++) {
            if (IMAGE_SNAP_BY_ORDINAL(names->u1.Ordinal)) continue;
            auto byName = (IMAGE_IMPORT_BY_NAME*)(base + names->u1.AddressOfData);
            if (strcmp(byName->Name, fn) != 0) continue;
            DWORD old; VirtualProtect(&iat->u1.Function, sizeof(void*), PAGE_READWRITE, &old);
            *orig = (void*)iat->u1.Function; iat->u1.Function = (ULONG_PTR)hook;
            VirtualProtect(&iat->u1.Function, sizeof(void*), old, &old);
            return true;
        }
    }
    return false;
}

// ---------- the game's own logs ----------
// Luau.log carries the mod's A2A lines (speech and commands) and the game scripts' own messages;
// default.log is the engine's log (state changes, errors, rejected actions). Both are read as they grow.
// Game lines go to our log as "GAME ..." (scripts) and "ENGINE ..." (engine), without the graphics and
// asset-loading chatter, so one file shows what was pressed, what the game did and what failed.
struct Tail {
    std::wstring path; DWORD fileId = 0; LONGLONG pos = 0; bool first = true; std::string partial;
    template <class F> void Poll(F onLine) {
        HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, 0, nullptr);
        if (f == INVALID_HANDLE_VALUE) return;
        BY_HANDLE_FILE_INFORMATION info; GetFileInformationByHandle(f, &info);
        LONGLONG size = ((LONGLONG)info.nFileSizeHigh << 32) | info.nFileSizeLow;
        if (first) { first = false; fileId = info.nFileIndexLow; pos = size; }       // skip the last session
        else if (info.nFileIndexLow != fileId || size < pos) { fileId = info.nFileIndexLow; pos = 0; partial.clear(); }
        if (size > pos) {
            LARGE_INTEGER li; li.QuadPart = pos; SetFilePointerEx(f, li, nullptr, FILE_BEGIN);
            std::string chunk((size_t)std::min<LONGLONG>(size - pos, 1 << 20), '\0'); DWORD got = 0;
            ReadFile(f, &chunk[0], (DWORD)chunk.size(), &got, nullptr); chunk.resize(got); pos += got;
            partial += chunk;
            size_t nl;
            while ((nl = partial.find('\n')) != std::string::npos) {
                std::string line = partial.substr(0, nl); partial.erase(0, nl + 1);
                while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
                if (!line.empty()) onLine(line);
            }
        }
        CloseHandle(f);
    }
};
// "[2026-11-10 15:08:15.332] [Info   |GameCoreEvents        ] text" -> "Info GameCoreEvents: text"
static std::string GameLine(const std::string& line) {
    if (line.size() < 30 || line[0] != '[') return line;
    size_t a = line.find("] [", 0); if (a == std::string::npos) return line;
    size_t b = line.find(']', a + 3); if (b == std::string::npos) return line;
    std::string tag = line.substr(a + 3, b - a - 3), level, cat;
    size_t bar = tag.find('|');
    level = tag.substr(0, bar); cat = bar == std::string::npos ? "" : tag.substr(bar + 1);
    auto trim = [](std::string s) { while (!s.empty() && s.back() == ' ') s.pop_back(); return s; };
    std::string text = line.substr(b + 1); while (!text.empty() && text[0] == ' ') text.erase(0, 1);
    return trim(level) + " " + trim(cat) + ": " + text;
}
static bool NoisyEngineLine(const std::string& l) {
    static const char* noisy[] = { "|Graphics", "|CoreAssetContext", "|AssetCooker", "Virtual Key Binding Conflict",
                                   "|Audio", "|Shader", "PSO Permutation", "|Texture" };
    for (auto n : noisy) if (l.find(n) != std::string::npos) return true;
    return false;
}
static DWORD WINAPI GameLogTail(void*) {
    wchar_t local[MAX_PATH]; GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    std::wstring dir = std::wstring(local) + L"\\Ashes of the Singularity II\\logs\\";
    Tail luau, engine; luau.path = dir + L"Luau.log"; engine.path = dir + L"default.log";
    for (int n = 0;; n++) {
        Sleep(30);
        luau.Poll([](const std::string& line) {
            if (line.find("A2A|") != std::string::npos) HandleLuaLine(line);
            else Log("GAME " + GameLine(line));
        });
        if (n % 10 == 0) engine.Poll([](const std::string& line) {
            if (line[0] != '[') { if (line.find_first_not_of(' ') != std::string::npos) Log("ENGINE   " + line.substr(line.find_first_not_of(' '))); return; }
            if (!NoisyEngineLine(line)) Log("ENGINE " + GameLine(line));
        });
    }
}
// ---------- startup ----------
// Once this copy of the game has its window: begin the log (rotating the old ones), write what was held
// back, and say the mod is loaded. The short-lived first copy never gets here.
static DWORD WINAPI StartWhenWindow(void*) {
    for (int i = 0; i < 1200 && !GameWindow(); i++) Sleep(100);
    if (!GameWindow()) return 0;
    {
        std::lock_guard<std::mutex> guard(logLock);
        RotateLogs();
        HANDLE f = CreateFileW((dataDir + L"a2access.log").c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS, 0, nullptr);
        if (f != INVALID_HANDLE_VALUE) { DWORD w; WriteFile(f, logBuffer.data(), (DWORD)logBuffer.size(), &w, nullptr); CloseHandle(f); }
        logBuffer.clear();
        logStarted = true;
    }
    Log("Game window found: log started");
    Speak("Ashes access loaded", true);
    return 0;
}
BOOL WINAPI DllMain(HMODULE h, DWORD reason, void*) {
    if (reason != DLL_PROCESS_ATTACH) return TRUE;
    self = h; DisableThreadLibraryCalls(h);
    wchar_t path[MAX_PATH]; GetModuleFileNameW(h, path, MAX_PATH);
    dllDir = path; dllDir = dllDir.substr(0, dllDir.find_last_of(L'\\') + 1);
    wchar_t local[MAX_PATH]; GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
    dataDir = std::wstring(local) + L"\\Ashes2 Access\\"; CreateDirectoryW(dataDir.c_str(), nullptr);
    SYSTEMTIME st; GetLocalTime(&st);
    wchar_t exe[MAX_PATH]; GetModuleFileNameW(nullptr, exe, MAX_PATH);
    Log(Fmt("Ashes 2 Access " VERSION " loaded, session %04u-%02u-%02u, game %s", st.wYear, st.wMonth, st.wDay, Utf8(exe).c_str()));
    Log("Log lines: KEY / MOUSE = what you pressed; SPOKEN = speech (! = interrupting); LUA = the mod's own steps; "
        "CMD = game commands with their result; UI / VKEY = game menu actions; GAME / ENGINE = the game's own log; "
        "ERROR / FAILED = something went wrong.");
    speechWake = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    bool hooked = PatchImport(GetModuleHandleW(nullptr), "USER32.dll", "SetWindowsHookExA", (void*)HookSetWindowsHookExA, (void**)&realSetWindowsHookExA);
    Log(hooked ? "Watching the game's keyboard hook" : "SetWindowsHookExA import not found; Enter on sliders not guarded");
    CloseHandle(CreateThread(nullptr, 0, SpeechWorker, nullptr, 0, nullptr));
    CloseHandle(CreateThread(nullptr, 0, GameLogTail, nullptr, 0, nullptr));
    CloseHandle(CreateThread(nullptr, 0, KeyHookThread, nullptr, 0, nullptr));
    CloseHandle(CreateThread(nullptr, 0, StartWhenWindow, nullptr, 0, nullptr));
    return TRUE;
}