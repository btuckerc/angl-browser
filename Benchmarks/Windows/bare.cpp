// Minimal Win32 control for isolating startup/profile cost from the angl shell.
// Only accepts the loopback fixture and an explicit disposable data directory.
#include <windows.h>
#include <wrl.h>
#include <WebView2.h>
#include <string>
#include <string_view>

using namespace Microsoft::WRL;
#define CHECK(operation) do { HRESULT code = (operation); if (FAILED(code)) { \
    PostQuitMessage(code); return code; } } while (false)

static LRESULT CALLBACK message(HWND hwnd, UINT event, WPARAM wp, LPARAM lp) {
    if (event == WM_CLOSE) { PostQuitMessage(0); return 0; }
    return DefWindowProcW(hwnd, event, wp, lp);
}

int WINAPI wWinMain(HINSTANCE app, HINSTANCE, PWSTR url, int show) {
    wchar_t folder[32768];
    auto count = GetEnvironmentVariableW(L"ANGL_PROFILE_DIR", folder, ARRAYSIZE(folder));
    std::wstring_view target(url);
    if (!count || count >= ARRAYSIZE(folder) || !target.starts_with(L"http://127.0.0.1:") ||
        target.find(L'@') != target.npos) return 1;
    if (FAILED(OleInitialize(nullptr))) return 2;
    WNDCLASSW wc{};
    wc.hInstance = app;
    wc.lpfnWndProc = message;
    wc.lpszClassName = L"Angl.Baseline";
    RegisterClassW(&wc);
    RECT rect = {0, 0, 784, 485};
    AdjustWindowRect(&rect, WS_OVERLAPPEDWINDOW, FALSE);
    HWND hwnd = CreateWindowW(wc.lpszClassName, L"Baseline", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
        0, 0, rect.right - rect.left, rect.bottom - rect.top, nullptr, nullptr, app, nullptr);
    if (!hwnd) return 3;
    ShowWindow(hwnd, show);

    ComPtr<ICoreWebView2Controller> owner;
    auto ready = Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
        [&](HRESULT hr, ICoreWebView2Controller* controller) -> HRESULT {
            CHECK(hr);
            owner = controller;
            RECT bounds{};
            GetClientRect(hwnd, &bounds);
            CHECK(controller->put_Bounds(bounds));
            CHECK(controller->put_IsVisible(TRUE));
            ComPtr<ICoreWebView2> web;
            CHECK(controller->get_CoreWebView2(&web));
            CHECK(web->Navigate(url));
            return S_OK;
        });
    auto environment = Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>(
        [&](HRESULT hr, ICoreWebView2Environment* base) -> HRESULT {
            CHECK(hr);
            ComPtr<ICoreWebView2Environment10> env;
            CHECK(base->QueryInterface(IID_PPV_ARGS(&env)));
            ComPtr<ICoreWebView2ControllerOptions> options;
            CHECK(env->CreateCoreWebView2ControllerOptions(&options));
#ifdef NAMED_PROFILE
            CHECK(options->put_ProfileName(L"angl-1"));
#endif
            CHECK(env->CreateCoreWebView2ControllerWithOptions(hwnd, options.Get(), ready.Get()));
            return S_OK;
        });
    auto data = std::wstring(folder) + L"\\WebView2";
    CHECK(CreateCoreWebView2EnvironmentWithOptions(nullptr, data.c_str(), nullptr, environment.Get()));
    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) { TranslateMessage(&msg); DispatchMessageW(&msg); }
    if (owner) owner->Close();
    owner.Reset();
    DestroyWindow(hwnd);
    OleUninitialize();
    return static_cast<int>(msg.wParam);
}
