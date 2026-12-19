// demo_bench.cpp — 暫用的自測程式，只用來驗證 Docker 環境和量測腳本是否正常。
// 正式數據請用 A 交付的 T0–T4 測資。
// 編譯：g++ -O2 -static -o demo_bench demo_bench.cpp
// 用法：demo_bench cpu <百萬次迴圈> | touch <MB> | lazy <MB> | pagecache <MB>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>

int main(int argc, char** argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: demo_bench cpu|touch|lazy|pagecache <N>\n");
        return 2;
    }
    const char* mode = argv[1];
    long n = atol(argv[2]);
    unsigned long long check = 0;

    if (!strcmp(mode, "cpu")) {
        volatile unsigned long long x = 1;
        for (long i = 0; i < n * 1000000L; i++) x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        check = x;
    } else if (!strcmp(mode, "touch") || !strcmp(mode, "lazy")) {
        size_t bytes = (size_t)n << 20;
        char* p = (char*)malloc(bytes);
        if (!p) { printf("{\"mode\":\"%s\",\"arg\":%ld,\"ok\":false}\n", mode, n); return 1; }
        if (!strcmp(mode, "touch"))
            for (size_t i = 0; i < bytes; i += 4096) p[i] = (char)i;  // 真的寫入每一頁
        check = (unsigned long long)(volatile char)p[0];
        free(p);
    } else if (!strcmp(mode, "pagecache")) {
        static char buf[1 << 20];
        memset(buf, 'x', sizeof buf);
        int fd = open("/tmp/pc.bin", O_CREAT | O_TRUNC | O_RDWR, 0644);
        if (fd < 0) { perror("open"); return 1; }
        for (long i = 0; i < n; i++) if (write(fd, buf, sizeof buf) < 0) { perror("write"); return 1; }
        lseek(fd, 0, SEEK_SET);
        ssize_t r;
        while ((r = read(fd, buf, sizeof buf)) > 0) check += (unsigned char)buf[0];
        close(fd);
    } else {
        fprintf(stderr, "unknown mode %s\n", mode);
        return 2;
    }
    printf("{\"mode\":\"%s\",\"arg\":%ld,\"ok\":true,\"check\":%llu}\n", mode, n, check);
    return 0;
}
