#include "blocker.h"
#include "domains.h"
#include <urlmon.h>
#include <shlwapi.h>
#include <memory>
#include <utility>

namespace angl {
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;

namespace {
const std::vector<std::wstring>& domains() {
    static const auto hosts = [] {
        auto module = GetModuleHandleW(nullptr);
        auto res = FindResourceW(module, L"ANGL_HOSTS", RT_RCDATA);
        if (!res) return std::vector<std::wstring>{};
        auto bytes = LockResource(LoadResource(module, res));
        return bytes ? blocking::parse({static_cast<const char*>(bytes), SizeofResource(module, res)})
                     : std::vector<std::wstring>{};
    }();
    return hosts;
}

bool blockedRequest(ICoreWebView2WebResourceRequestedEventArgs* args) {
    COREWEBVIEW2_WEB_RESOURCE_CONTEXT kind;
    // A direct visit (and a subframe document) should still navigate normally.
    if (FAILED(args->get_ResourceContext(&kind)) || kind == COREWEBVIEW2_WEB_RESOURCE_CONTEXT_DOCUMENT)
        return false;
    ComPtr<ICoreWebView2WebResourceRequest> request;
    if (FAILED(args->get_Request(&request)) || !request) return false;
    LPWSTR raw = nullptr;
    if (FAILED(request->get_Uri(&raw)) || !raw) return false;
    std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> url(raw, CoTaskMemFree);
    // WebView2 matches its glob against the entire URL. Verify the actual host
    // here in case the match was in the path, query or a misleading suffix.
    ComPtr<IUri> uri;
    if (FAILED(CreateUri(url.get(), Uri_CREATE_CANONICALIZE, 0, &uri))) return false;
    DWORD scheme = 0;
    if (FAILED(uri->GetScheme(&scheme)) || (scheme != URL_SCHEME_HTTP && scheme != URL_SCHEME_HTTPS))
        return false;
    BSTR host = nullptr;
    if (uri->GetHost(&host) != S_OK || !host) return false;
    const bool match = blocking::contains(domains(), {host, SysStringLen(host)});
    SysFreeString(host);
    return match;
}
}

HRESULT attachBlocker(ICoreWebView2* web, std::function<bool()> enabled) {
    if (!web || !enabled) return E_INVALIDARG;
    ComPtr<ICoreWebView2_22> current;
    HRESULT hr = web->QueryInterface(IID_PPV_ARGS(&current));
    if (FAILED(hr)) return hr;
    if (domains().empty()) return HRESULT_FROM_WIN32(ERROR_INVALID_DATA);
    ComPtr<ICoreWebView2Environment> environment;
    hr = current->get_Environment(&environment);
    if (FAILED(hr)) return hr;

    // Keep ordinary requests entirely inside Chromium. Filter document-owned
    // resources only. A shared worker can serve tabs with different policies.
    for (const auto& host : domains()) {
        const auto glob = L"http*://*" + host + L"*";
        hr = current->AddWebResourceRequestedFilterWithRequestSourceKinds(
            glob.c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
            COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_DOCUMENT);
        if (FAILED(hr)) return hr;
    }
    auto handler = Callback<ICoreWebView2WebResourceRequestedEventHandler>(
        [environment, enabled = std::move(enabled)](ICoreWebView2*,
            ICoreWebView2WebResourceRequestedEventArgs* args) -> HRESULT {
            try {
                if (!enabled() || !blockedRequest(args)) return S_OK;
                ComPtr<ICoreWebView2WebResourceResponse> response;
                const auto result = environment->CreateWebResourceResponse(nullptr, 403, L"Blocked by angl",
                    L"Content-Length: 0\r\nCache-Control: no-store\r\n", &response);
                return FAILED(result) ? result : args->put_Response(response.Get());
            } catch (...) {
                return E_FAIL;
            }
        });
    if (!handler) return E_OUTOFMEMORY;
    EventRegistrationToken token{};
    return web->add_WebResourceRequested(handler.Get(), &token);
}
}
