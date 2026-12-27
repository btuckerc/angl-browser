#pragma once

#include <algorithm>
#include <string>
#include <string_view>
#include <vector>

namespace angl::blocking {
// Embedded ASCII data, shared with WebKit. Parse once per process. Reject an
// entire malformed list so the UI can report an unavailable blocker.
inline std::vector<std::wstring> parse(std::string_view lines) {
    std::vector<std::wstring> hosts;
    while (!lines.empty()) {
        const auto end = lines.find('\n');
        auto line = lines.substr(0, end);
        lines.remove_prefix(end == lines.npos ? lines.size() : end + 1);
        if (line.ends_with('\r')) line.remove_suffix(1);
        if (line.empty()) continue;
        if (line.size() > 253 || line.starts_with('.') || line.ends_with('.') ||
            line.find('.') == line.npos || line.find("..") != line.npos ||
            line.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789.-") != line.npos) return {};
        hosts.emplace_back(line.begin(), line.end());
    }
    std::sort(hosts.begin(), hosts.end());
    hosts.erase(std::unique(hosts.begin(), hosts.end()), hosts.end());
    return hosts;
}

// Host is the lowercase, canonical host from IUri. Match label boundaries,
// including the DNS root dot, without allocating a string at each suffix.
inline bool contains(const std::vector<std::wstring>& hosts, std::wstring_view host) {
    if (host.ends_with(L'.')) host.remove_suffix(1);
    for (;;) {
        const auto dot = host.find(L'.');
        if (dot == host.npos) return false;
        if (std::binary_search(hosts.begin(), hosts.end(), host)) return true;
        host.remove_prefix(dot + 1);
    }
}
}
