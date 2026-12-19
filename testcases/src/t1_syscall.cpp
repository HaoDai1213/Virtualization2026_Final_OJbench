// T1 syscall 密集
// 用法：t1_syscall getpid [次數=5000000]
//       t1_syscall file   [次數=50000]    反覆 open / write 4KB / close 同一個小檔
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/syscall.h>
#include <unistd.h>
#include "report.h"

int main(int argc, char** argv) {
    const char* mode = argc > 1 ? argv[1] : "getpid";
    bool file = strcmp(mode, "file") == 0;
    long long n = argc > 2 ? atoll(argv[2]) : (file ? 50000 : 5000000);
    double t0 = now_ms();

    if (file) {
        static char buf[4096];
        for (long long i = 0; i < n; i++) {
            int fd = open("t1_small.dat", O_WRONLY | O_CREAT | O_TRUNC, 0644);
            if (fd < 0) { perror("t1_syscall: open t1_small.dat"); return 1; }
            if (write(fd, buf, sizeof buf) < 0) { perror("t1_syscall: write"); return 1; }
            close(fd);
        }
        unlink("t1_small.dat");
    } else {
        for (long long i = 0; i < n; i++) syscall(SYS_getpid);  // 直接走 syscall，避開 glibc 快取
    }

    char extra[64];
    snprintf(extra, sizeof extra, "\"mode\":\"%s\",\"iters\":%lld", file ? "file" : "getpid", n);
    report("t1_syscall", t0, extra);
}
