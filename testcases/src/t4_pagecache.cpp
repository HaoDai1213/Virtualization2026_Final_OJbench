// T4 Page cache：建立大檔後反覆循序讀寫；程式本身只用 1MB 緩衝區
// 用法：t4_pagecache [檔案MB=512] [輪數=3]
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <unistd.h>
#include "report.h"

static char buf[1 << 20];  // 1MB

static void write_all(int fd, long long mb) {
    lseek(fd, 0, SEEK_SET);
    for (long long i = 0; i < mb; i++)
        if (write(fd, buf, sizeof buf) < 0) { perror("t4_pagecache: write"); exit(1); }
}

static void read_all(int fd) {
    lseek(fd, 0, SEEK_SET);
    while (read(fd, buf, sizeof buf) > 0) {}
}

int main(int argc, char** argv) {
    long long mb = argc > 1 ? atoll(argv[1]) : 512;
    int rounds = argc > 2 ? atoi(argv[2]) : 3;
    double t0 = now_ms();

    int fd = open("t4_big.dat", O_RDWR | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) { perror("t4_pagecache: open t4_big.dat"); return 1; }
    write_all(fd, mb);
    for (int r = 0; r < rounds; r++) {
        read_all(fd);
        write_all(fd, mb);
    }
    close(fd);
    unlink("t4_big.dat");

    char extra[64];
    snprintf(extra, sizeof extra, "\"file_mb\":%lld,\"rounds\":%d", mb, rounds);
    report("t4_pagecache", t0, extra);
}
