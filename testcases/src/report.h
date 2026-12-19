// 共用：計時，並在結束前於 stdout 印一行 JSON
#pragma once
#include <cstdio>
#include <sys/resource.h>
#include <time.h>

inline double now_ms() {
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1e3 + ts.tv_nsec / 1e6;
}

// extra 是測資自己的欄位，例如 "\"iters\":100"
inline void report(const char* test, double start_ms, const char* extra) {
    rusage ru;
    getrusage(RUSAGE_SELF, &ru);
    printf("{\"test\":\"%s\",%s,\"wall_ms\":%.3f,\"user_ms\":%.3f,\"sys_ms\":%.3f,\"maxrss_kb\":%ld}\n",
           test, extra, now_ms() - start_ms,
           ru.ru_utime.tv_sec * 1e3 + ru.ru_utime.tv_usec / 1e3,
           ru.ru_stime.tv_sec * 1e3 + ru.ru_stime.tv_usec / 1e3,
           ru.ru_maxrss);
    fflush(stdout);
}
