// T2 Lazy allocation：宣告一大塊記憶體，只寫入其中 k MB
// 用法：t2_lazy [宣告MB=512] [寫入MB=0]
#include <cstdlib>
#include <sys/mman.h>
#include <unistd.h>
#include "report.h"

int main(int argc, char** argv) {
    long long reserve = argc > 1 ? atoll(argv[1]) : 512;
    long long touch = argc > 2 ? atoll(argv[2]) : 0;
    double t0 = now_ms();

    // MAP_NORESERVE：Guest 只有 256MB 時，宣告 512MB 也不會被 overcommit 檢查擋掉
    char* p = (char*)mmap(nullptr, reserve << 20, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) return 1;
    for (long long off = 0; off < (touch << 20); off += 4096) p[off] = 1;  // 每頁寫一個位元組

    usleep(200000);  // 停 200ms，讓外部取樣看得到讀數

    char extra[64];
    snprintf(extra, sizeof extra, "\"reserve_mb\":%lld,\"touch_mb\":%lld", reserve, touch);
    report("t2_lazy", t0, extra);
}
