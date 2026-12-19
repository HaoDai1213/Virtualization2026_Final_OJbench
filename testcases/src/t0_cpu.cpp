// T0 CPU 校準：純計算迴圈，不做 syscall
// 用法：t0_cpu [迴圈次數=800000000]
#include <cstdlib>
#include "report.h"

volatile unsigned long long sink;

int main(int argc, char** argv) {
    long long n = argc > 1 ? atoll(argv[1]) : 800000000LL;
    double t0 = now_ms();

    unsigned long long x = 12345;
    for (long long i = 0; i < n; i++) {
        x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        x ^= x >> 29;
    }
    sink = x;

    char extra[64];
    snprintf(extra, sizeof extra, "\"iters\":%lld", n);
    report("t0_cpu", t0, extra);
}
