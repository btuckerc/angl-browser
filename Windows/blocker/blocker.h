#pragma once

#include <windows.h>
#include <wrl.h>
#include <WebView2.h>
#include <functional>

namespace angl {
// Install once, before the first navigation. The callback must not retain the
// WebView or its owner. It returns the top-level site's current preference.
HRESULT attachBlocker(ICoreWebView2* web, std::function<bool()> enabled);
}
