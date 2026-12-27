#include "browser.h"

#include <shellapi.h>
#include <shlobj.h>
#include <filesystem>
#include <stdexcept>

namespace fs = std::filesystem;
using namespace angl;

namespace {

Text profileDirectory() {
    wchar_t env[32768]{};
    DWORD count = GetEnvironmentVariableW(L"ANGL_PROFILE_DIR", env, ARRAYSIZE(env));
    fs::path dir;
    if (count) {
        if (count >= ARRAYSIZE(env)) throw std::runtime_error("Invalid profile path");
        dir = env;
        if (!dir.is_absolute()) throw std::runtime_error("ANGL_PROFILE_DIR must be absolute");
    } else {
#ifdef ANGL_SMOKE
        throw std::runtime_error("Smoke tests require a disposable ANGL_PROFILE_DIR");
#else
        PWSTR data = nullptr;
        if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_CREATE, nullptr, &data)))
            throw std::runtime_error("Cannot locate LocalAppData");
        dir = fs::path(data) / L"angl";
        CoTaskMemFree(data);
#endif
    }
    fs::create_directories(dir);
    return fs::canonical(dir).wstring();
}

Text launchUrl() {
    int count = 0;
    auto args = CommandLineToArgvW(GetCommandLineW(), &count);
    Text url;
    if (args && count == 2 && webUrl(args[1])) url = args[1];
    LocalFree(args);
    return url;
}

int launch(int show) {
    auto root = profileDirectory();
    auto url = launchUrl();
    auto cls = L"angl.browser." + std::to_wstring(std::hash<Text>{}(lower(root)));
    // Serialize writers even if different login sessions open the same profile.
    auto lock = CreateFileW((root + L"\\active.lock").c_str(), GENERIC_WRITE, 0, nullptr,
                            OPEN_ALWAYS, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr);
    if (lock == INVALID_HANDLE_VALUE) {
        if (GetLastError() == ERROR_SHARING_VIOLATION) {
            if (HWND existing = FindWindowW(cls.c_str(), nullptr)) {
                if (IsIconic(existing)) ShowWindow(existing, SW_RESTORE);
                SetForegroundWindow(existing);
                if (!url.empty()) {
                    COPYDATASTRUCT data{1, static_cast<DWORD>((url.size() + 1) * sizeof(wchar_t)), url.data()};
                    SendMessageTimeoutW(existing, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data),
                                        SMTO_ABORTIFHUNG, 3000, nullptr);
                }
                return 0;
            }
            throw std::runtime_error("This profile is already open in another session");
        }
        throw std::runtime_error("Unable to write to the profile directory");
    }
    std::unique_ptr<void, decltype(&CloseHandle)> guard(lock, CloseHandle);
    Browser browser(root);
    if (!browser.create(cls, std::move(url), show)) throw std::runtime_error("Could not create browser window");
    return browser.run();
}

} // namespace

#ifdef ANGL_SMOKE
int smokeDesktop();
#endif

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int show) {
#ifdef ANGL_SMOKE
    if (!GetEnvironmentVariableW(L"ANGL_SMOKE_CHILD", nullptr, 0)) return smokeDesktop();
#endif
    if (FAILED(OleInitialize(nullptr))) return 1;
    INITCOMMONCONTROLSEX init{sizeof(init), ICC_STANDARD_CLASSES | ICC_WIN95_CLASSES};
    InitCommonControlsEx(&init);
    int result = 1;
    try {
        result = launch(show);
    } catch (const std::exception& e) {
#ifndef ANGL_SMOKE
        MessageBoxA(nullptr, e.what(), "angl could not start", MB_ICONERROR | MB_OK);
#else
        OutputDebugStringA(e.what());
#endif
    }
    OleUninitialize();
    return result;
}
