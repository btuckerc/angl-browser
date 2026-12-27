// Build from Windows/ with a C++20 compiler, then run with ../Shared/hosts.txt.
#include "../domains.h"
#include <cassert>
#include <fstream>
#include <iterator>

int main(int argc, char** argv) {
    using namespace angl::blocking;
    assert(argc == 2);
    std::ifstream data(argv[1], std::ios::binary);
    assert(data);
    const std::string input(std::istreambuf_iterator<char>{data}, {});
    const auto hosts = parse(input);
    assert(!hosts.empty());
    for (const auto& host : hosts) {
        assert(contains(hosts, host));
        assert(contains(hosts, L"a.b." + host + L"."));
        assert(!contains(hosts, host + L".example"));
    }
    assert(contains(hosts, L"ad.doubleclick.net"));
    assert(!contains(hosts, L"nodoubleclick.net"));
    assert(!contains(hosts, L"example.com"));
    assert(!contains(hosts, L""));
    assert(!contains(hosts, L"."));
    assert(parse("test.com\r\nother.example\r\ntest.com").size() == 2);
    for (auto bad : {"", ".*", "host", ".host", "a..b", "a/b.c", "a.com\n*"})
        assert(parse(bad).empty());
}
