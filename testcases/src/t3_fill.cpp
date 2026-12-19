// T3 寫滿記憶體：逐頁寫入 N MB，每 8MB 在 stderr 印一次進度
// 用法：t3_fill [MB=100]
// 超過上限會被 OOM kill（結束碼 137），這時不會印 JSON
#include <cstdlib>
#include <sys/mman.h>
#include <unistd.h>
#include "report.h"

int main(int argc, char** argv) {
    long long mb = argc > 1 ? atoll(argv[1]) : 100;
    double t0 = now_ms();

    char* p = (char*)mmap(nullptr, mb << 20, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    if (p == MAP_FAILED) return 1;
    for (long long off = 0; off < (mb << 20); off += 4096) {
        p[off] = 1;
        if ((off + 4096) % (8 << 20) == 0) fprintf(stderr, "progress_mb=%lld\n", (off + 4096) >> 20);
    }

    usleep(200000);  // 停 200ms，讓外部取樣看得到讀數

    char extra[32];
    snprintf(extra, sizeof extra, "\"mb\":%lld", mb);
    report("t3_fill", t0, extra);
}
