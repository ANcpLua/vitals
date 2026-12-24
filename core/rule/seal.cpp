// The seal of the core. Sealed itself.
//
// The compiler reads every sealed file as bytes, adds them up and compares the sum with SEAL.h.
// One changed byte in core/ and nothing that belongs to Vitals compiles any more, for a person, an
// agent and an agent's helper alike. The message below is what they read, so it names the way out.
#include "vitals_core.h"
#include "SEAL.h"

#pragma clang diagnostic ignored "-Wc23-extensions"

namespace {

template <unsigned long N>
constexpr unsigned long long add(unsigned long long sum, const unsigned char (&bytes)[N]) {
    for (unsigned long i = 0; i < N; i++) sum = (sum ^ bytes[i]) * 1099511628211ull;   // FNV-1a
    return (sum ^ N) * 1099511628211ull;
}

// The list is part of the sum: core/seal.py checks that it names every file in core/.
constexpr unsigned char f0[] = {
#embed "include/vitals_core.h"
};
constexpr unsigned char f1[] = {
#embed "rule.c"
};
constexpr unsigned char f2[] = {
#embed "seal.cpp"
};
constexpr unsigned char f3[] = {
#embed "../platform/include/vitals_platform.h"
};
constexpr unsigned char f4[] = {
#embed "../platform/platform.c"
};
constexpr unsigned char f5[] = {
#embed "../guard/main.c"
};
constexpr unsigned char f6[] = {
#embed "../host/main.c"
};
constexpr unsigned char f7[] = {
#embed "../test/check.c"
};
constexpr unsigned char f8[] = {
#embed "../test/spin.c"
};
constexpr unsigned char f9[] = {
#embed "../test/enforce.py"
};
constexpr unsigned char f10[] = {
#embed "../test/seal_test.py"
};
constexpr unsigned char f11[] = {
#embed "../seal.py"
};
constexpr unsigned char f12[] = {
#embed "../install-guard.sh"
};
constexpr unsigned char f13[] = {
#embed "../dev.ancplua.vitals-guard.plist"
};
constexpr unsigned char f14[] = {
#embed "../build.sh"
};

constexpr unsigned long long sum =
    add(add(add(add(add(add(add(add(add(add(add(add(add(add(add(14695981039346656037ull,
        f0), f1), f2), f3), f4), f5), f6), f7), f8), f9), f10), f11), f12), f13), f14);

static_assert(sum == VITALS_SEAL,
    "THE VITALS CORE IS SEALED. You changed a file in core/, so Vitals does not build. "
    "Undo it with: git restore --source=origin/main --staged --worktree -- core/   "
    "To add or change a feature, write an adapter instead: adapters/README.md, two small files. "
    "The version installed on the Mac keeps running. Do not edit core/rule/SEAL.h: "
    "only Alexander breaks the seal.");

}  // namespace

extern "C" uint64_t vc_seal(void) { return sum; }
