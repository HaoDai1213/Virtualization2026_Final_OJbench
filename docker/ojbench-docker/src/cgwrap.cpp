// cgwrap.cpp — 在容器內當 PID 1 執行受測程式；受測程式結束後、容器 cgroup 還在時，
// 讀取 cgroup v2 指標並輸出一行 "@@CG key=value ..."。
//
// 為什麼要這樣做：容器一結束 cgroup 就被刪掉，從主機端事後讀不到 memory.peak 等檔案。
// 由 wrapper 在容器內等受測程式結束後再讀，就一定讀得到。
//
// 編譯：g++ -O2 -static -o cgwrap cgwrap.cpp
// 用法：cgwrap <受測程式絕對路徑> [參數...]   或   cgwrap --noop（量啟動時間用）
// 環境變數：
//   CG_ROOT       cgroup 目錄，預設 /sys/fs/cgroup（容器內 cgroupns=private 時就是本容器的 cgroup）
//   CG_SAMPLE_MS  執行中取樣 memory.stat / memory.current 的間隔（毫秒），預設 10；0 = 不取樣

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <map>
#include <string>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

static std::string cg_root;

static double now_ms(clockid_t clk) {
    timespec ts;
    clock_gettime(clk, &ts);
    return ts.tv_sec * 1e3 + ts.tv_nsec / 1e6;
}

static bool read_text(const char* name, std::string& out) {
    std::string path = cg_root + "/" + name;
    FILE* f = fopen(path.c_str(), "r");
    if (!f) return false;
    char buf[8192];
    size_t n;
    out.clear();
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) out.append(buf, n);
    fclose(f);
    return true;
}

// 檔案不存在回傳 -1；內容是 "max" 回傳 -2
static long long read_num(const char* name) {
    std::string s;
    if (!read_text(name, s) || s.empty()) return -1;
    if (s.compare(0, 3, "max") == 0) return -2;
    return atoll(s.c_str());
}

using KV = std::map<std::string, long long>;

static KV read_kv(const char* name) {
    KV kv;
    std::string s;
    if (!read_text(name, s)) return kv;
    size_t pos = 0;
    while (pos < s.size()) {
        size_t eol = s.find('\n', pos);
        if (eol == std::string::npos) eol = s.size();
        std::string line = s.substr(pos, eol - pos);
        size_t sp = line.find(' ');
        if (sp != std::string::npos) kv[line.substr(0, sp)] = atoll(line.c_str() + sp + 1);
        pos = eol + 1;
    }
    return kv;
}

static long long get(const KV& kv, const char* k) {
    auto it = kv.find(k);
    return it == kv.end() ? -1 : it->second;
}

static long long mx(long long a, long long b) { return a > b ? a : b; }

static double tv_ms(const timeval& tv) { return tv.tv_sec * 1e3 + tv.tv_usec / 1e3; }

int main(int argc, char** argv) {
    const char* root = getenv("CG_ROOT");
    cg_root = root ? root : "/sys/fs/cgroup";

    if (argc >= 2 && strcmp(argv[1], "--noop") == 0) {
        printf("@@CG start_epoch_ms=%.3f\n", now_ms(CLOCK_REALTIME));
        return 0;
    }
    if (argc < 2) {
        fprintf(stderr, "usage: cgwrap <program> [args...] | cgwrap --noop\n");
        return 2;
    }
    const char* s = getenv("CG_SAMPLE_MS");
    int sample_ms = s ? atoi(s) : 10;
    if (sample_ms < 0) sample_ms = 0;

    double start_epoch = now_ms(CLOCK_REALTIME);
    fflush(stdout);
    double t0 = now_ms(CLOCK_MONOTONIC);
    pid_t pid = fork();
    if (pid < 0) { perror("fork"); return 125; }
    if (pid == 0) {
        execv(argv[1], argv + 1);
        perror("execv");
        _exit(127);
    }

    int status = 0;
    struct rusage ru;
    memset(&ru, 0, sizeof ru);
    long long anon_max = -1, file_max = -1, cur_max = -1;
    long samples = 0;
    for (;;) {
        pid_t r = wait4(pid, &status, sample_ms > 0 ? WNOHANG : 0, &ru);
        if (r == pid) break;
        if (r < 0) {
            if (errno == EINTR) continue;
            perror("wait4");
            return 125;
        }
        // r == 0：還在跑，取樣一次
        KV ms = read_kv("memory.stat");
        anon_max = mx(anon_max, get(ms, "anon"));
        file_max = mx(file_max, get(ms, "file"));
        cur_max = mx(cur_max, read_num("memory.current"));
        samples++;
        timespec ts{sample_ms / 1000, (sample_ms % 1000) * 1000000L};
        nanosleep(&ts, nullptr);
    }
    double t1 = now_ms(CLOCK_MONOTONIC);

    int exit_code, sig = 0;
    if (WIFEXITED(status)) exit_code = WEXITSTATUS(status);
    else { sig = WTERMSIG(status); exit_code = 128 + sig; }

    // 受測程式已結束，但容器（與 cgroup）還在：讀最終值
    KV cpu = read_kv("cpu.stat");
    KV mstat = read_kv("memory.stat");
    KV ev = read_kv("memory.events");
    long long cur_end = read_num("memory.current");
    long long peak = read_num("memory.peak");
    long long mem_max = read_num("memory.max");
    std::string cpu_max_s;
    if (read_text("cpu.max", cpu_max_s)) {
        for (char& c : cpu_max_s) if (c == ' ') c = '/';
        while (!cpu_max_s.empty() && (cpu_max_s.back() == '\n')) cpu_max_s.pop_back();
    } else cpu_max_s = "NA";

    // 結束後的值也納入最大值（短程式可能一次都沒取樣到）
    anon_max = mx(anon_max, get(mstat, "anon"));
    file_max = mx(file_max, get(mstat, "file"));
    cur_max = mx(cur_max, cur_end);

    printf("@@CG start_epoch_ms=%.3f wall_ms=%.3f user_ms=%.3f sys_ms=%.3f maxrss_kb=%ld "
           "exit_code=%d signal=%d "
           "usage_usec=%lld user_usec=%lld system_usec=%lld nr_periods=%lld nr_throttled=%lld throttled_usec=%lld "
           "mem_current_end=%lld mem_current_max=%lld mem_peak=%lld "
           "anon_end=%lld file_end=%lld anon_max=%lld file_max=%lld "
           "ev_max=%lld ev_oom=%lld ev_oom_kill=%lld "
           "samples=%ld sample_ms=%d mem_max=%lld cpu_max=%s\n",
           start_epoch, t1 - t0, tv_ms(ru.ru_utime), tv_ms(ru.ru_stime), ru.ru_maxrss,
           exit_code, sig,
           get(cpu, "usage_usec"), get(cpu, "user_usec"), get(cpu, "system_usec"),
           get(cpu, "nr_periods"), get(cpu, "nr_throttled"), get(cpu, "throttled_usec"),
           cur_end, cur_max, peak,
           get(mstat, "anon"), get(mstat, "file"), anon_max, file_max,
           get(ev, "max"), get(ev, "oom"), get(ev, "oom_kill"),
           samples, sample_ms, mem_max, cpu_max_s.c_str());
    fflush(stdout);
    return exit_code;
}
