// ojrun — 在沙盒「內部」執行一支測資，並在程式結束前一刻讀 cgroup v2 數值。
//
// 為什麼放在沙盒內：Docker 容器結束後 cgroup 會被刪除；Firecracker 的 cgroup 在 Guest 內。
// 由同一支 ojrun 在兩種沙盒內讀同一組檔案，欄位定義就完全一致。
//
// 用法：
//   ojrun [選項] -- <程式> [參數...]
//
// 選項：
//   --cgroup self|create|none  self   ：讀自己所在的 cgroup（Docker 容器，cgroupns 下即 /sys/fs/cgroup）
//                              create ：在 --cg-root 下為這次執行建立新的 cgroup（Firecracker Guest、裸機）
//                              none   ：不讀 cgroup（只有 getrusage）
//   --cg-root PATH             create 模式的父 cgroup（預設 /sys/fs/cgroup/ojbench）
//   --mem-max SIZE             create 模式的 memory.max（預設 128M）
//   --cpu-max "Q P"            create 模式的 cpu.max（預設 "100000 100000"，即 1 CPU）
//   --sample-ms N              每 N ms 取樣 memory.current 與 memory.stat（預設 10，0 = 關閉）
//                              self 模式下取樣的 CPU 會算進容器的 cpu.stat，CPU 類測資建議設 0
//   --timeout-ms N             超過 N ms wall time 就 SIGKILL（預設 0 = 不限）
//   --workdir DIR              子程式的工作目錄
//   --trace FILE               把每次取樣寫成 CSV（t_ms,current,anon,file），畫時間序列用
//   --keep-cgroup              create 模式結束後不刪除 cgroup
//
// 輸出（stdout，各一行）：
//   OJRUN_PROG <子程式 stdout 的最後一行，即測資的 JSON；沒有就是 null>
//   OJRUN k=v k=v ...          外部量到的所有數值，欄位見 README
// 子程式的 stderr 原樣轉送到 ojrun 的 stderr。
#include "common.hpp"

#include <dirent.h>
#include <fcntl.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>

#include <cmath>
#include <map>
#include <sstream>

namespace {

// ---------- 小工具 ----------

bool read_file(const std::string& path, std::string& out) {
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    out.clear();
    char buf[8192];
    ssize_t n;
    while ((n = read(fd, buf, sizeof buf)) > 0) out.append(buf, static_cast<size_t>(n));
    close(fd);
    return n >= 0;
}

bool write_file(const std::string& path, const std::string& data) {
    int fd = open(path.c_str(), O_WRONLY | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t n = write(fd, data.data(), data.size());
    close(fd);
    return n == static_cast<ssize_t>(data.size());
}

bool exists(const std::string& path) {
    struct stat st;
    return stat(path.c_str(), &st) == 0;
}

// 讀單一數字的檔案（memory.current、memory.peak）；"max" 回傳 -2，不存在回傳 -1
long long read_num(const std::string& path) {
    std::string s;
    if (!read_file(path, s)) return -1;
    if (s.compare(0, 3, "max") == 0) return -2;
    return std::strtoll(s.c_str(), nullptr, 10);
}

// 讀 "key value" 格式（cpu.stat、memory.stat、memory.events）
std::map<std::string, long long> read_kv(const std::string& path) {
    std::map<std::string, long long> m;
    std::string s;
    if (!read_file(path, s)) return m;
    std::istringstream is(s);
    std::string k;
    long long v;
    while (is >> k >> v) m[k] = v;
    return m;
}

long long get(const std::map<std::string, long long>& m, const char* k, long long def = -1) {
    auto it = m.find(k);
    return it == m.end() ? def : it->second;
}

long long delta(const std::map<std::string, long long>& a, const std::map<std::string, long long>& b, const char* k) {
    long long x = get(a, k), y = get(b, k);
    if (x < 0 || y < 0) return -1;
    return y - x;
}

// 從 memory.stat 只抓取樣需要的三個欄位（比 map 快，取樣器每 10ms 跑一次）
void fast_memstat(const std::string& path, long long& anon, long long& file, long long& shmem) {
    anon = file = shmem = -1;
    std::string s;
    if (!read_file(path, s)) return;
    auto pick = [&](const char* key, long long& out) {
        size_t klen = std::strlen(key);
        size_t pos = 0;
        while ((pos = s.find(key, pos)) != std::string::npos) {
            if ((pos == 0 || s[pos - 1] == '\n') && pos + klen < s.size() && s[pos + klen] == ' ') {
                out = std::strtoll(s.c_str() + pos + klen + 1, nullptr, 10);
                return;
            }
            pos += klen;
        }
    };
    pick("anon", anon);
    pick("file", file);
    pick("shmem", shmem);
}

std::string dirname_of(const std::string& p) {
    size_t i = p.find_last_of('/');
    if (i == std::string::npos || i == 0) return "/";
    return p.substr(0, i);
}

// 找出自己所在的 cgroup v2 目錄
std::string self_cgroup_dir() {
    std::string s;
    if (!read_file("/proc/self/cgroup", s)) return "";
    std::istringstream is(s);
    std::string line;
    while (std::getline(is, line))
        if (line.compare(0, 3, "0::") == 0) {
            std::string rel = line.substr(3);
            if (rel == "/") return "/sys/fs/cgroup";
            return "/sys/fs/cgroup" + rel;
        }
    return "";
}

// ---------- /proc/stat：steal 與忙碌時間（只算這個行程可用的 CPU） ----------

struct CpuTimes {
    long long steal = 0, busy = 0, total = 0;  // 單位：USER_HZ tick
    bool ok = false;
};

CpuTimes read_proc_stat(const cpu_set_t& mask) {
    CpuTimes t;
    std::string s;
    if (!read_file("/proc/stat", s)) return t;
    std::istringstream is(s);
    std::string line;
    while (std::getline(is, line)) {
        if (line.compare(0, 3, "cpu") != 0 || line.size() < 4 || line[3] == ' ') continue;
        int id = std::atoi(line.c_str() + 3);
        if (id < 0 || id >= CPU_SETSIZE || !CPU_ISSET(id, &mask)) continue;
        std::istringstream ls(line.substr(line.find(' ')));
        long long v[10] = {0};
        for (int i = 0; i < 10 && (ls >> v[i]); ++i) {}
        // user nice system idle iowait irq softirq steal guest guest_nice
        long long idle = v[3] + v[4];
        long long nonidle = v[0] + v[1] + v[2] + v[5] + v[6];
        t.steal += v[7];
        t.busy += nonidle;
        t.total += idle + nonidle + v[7];
        t.ok = true;
    }
    return t;
}

// ---------- 參數 ----------

struct Opts {
    std::string cg_mode = "self";
    std::string cg_root = "/sys/fs/cgroup/ojbench";
    std::string mem_max = "128M";
    std::string cpu_max = "100000 100000";
    long sample_ms = 10;
    long timeout_ms = 0;
    std::string workdir;
    std::string trace;
    bool keep_cgroup = false;
    std::vector<char*> cmd;
};

[[noreturn]] void usage() {
    std::fprintf(stderr,
                 "usage: ojrun [--cgroup self|create|none] [--cg-root P] [--mem-max 128M] [--cpu-max \"Q P\"]\n"
                 "             [--sample-ms 10] [--timeout-ms 0] [--workdir D] [--trace F] [--keep-cgroup]\n"
                 "             -- prog [args...]\n");
    std::exit(2);
}

Opts parse(int argc, char** argv) {
    Opts o;
    int i = 1;
    auto need = [&](const char* name) -> const char* {
        if (i + 1 >= argc) oj::die("missing value for %s", name);
        return argv[++i];
    };
    for (; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--") {
            ++i;
            break;
        } else if (a == "--cgroup") o.cg_mode = need("--cgroup");
        else if (a == "--cg-root") o.cg_root = need("--cg-root");
        else if (a == "--mem-max") o.mem_max = need("--mem-max");
        else if (a == "--cpu-max") o.cpu_max = need("--cpu-max");
        else if (a == "--sample-ms") o.sample_ms = std::atol(need("--sample-ms"));
        else if (a == "--timeout-ms") o.timeout_ms = std::atol(need("--timeout-ms"));
        else if (a == "--workdir") o.workdir = need("--workdir");
        else if (a == "--trace") o.trace = need("--trace");
        else if (a == "--keep-cgroup") o.keep_cgroup = true;
        else if (a == "-h" || a == "--help") usage();
        else oj::die("unknown option %s", a.c_str());
    }
    for (; i < argc; ++i) o.cmd.push_back(argv[i]);
    o.cmd.push_back(nullptr);
    if (o.cmd.size() < 2) usage();
    if (o.cg_mode != "self" && o.cg_mode != "create" && o.cg_mode != "none") usage();
    return o;
}

// create 模式：準備 <cg_root>/run_<pid>_<ns>，並設定限制
std::string create_cgroup(const Opts& o) {
    const std::string parent = dirname_of(o.cg_root);
    // 父層需開放 memory 與 cpu 控制器給子層（root cgroup 不受 no-internal-process 限制）
    std::string ctrl;
    read_file(parent + "/cgroup.subtree_control", ctrl);
    if (ctrl.find("memory") == std::string::npos || ctrl.find("cpu") == std::string::npos)
        write_file(parent + "/cgroup.subtree_control", "+memory +cpu");
    if (!exists(o.cg_root) && mkdir(o.cg_root.c_str(), 0755) != 0 && errno != EEXIST)
        oj::die("mkdir cg-root failed: %s", std::strerror(errno));
    read_file(o.cg_root + "/cgroup.subtree_control", ctrl);
    if (ctrl.find("memory") == std::string::npos || ctrl.find("cpu") == std::string::npos)
        if (!write_file(o.cg_root + "/cgroup.subtree_control", "+memory +cpu"))
            oj::die("cannot enable +memory +cpu in %s/cgroup.subtree_control (need root, cgroup v2)",
                    o.cg_root.c_str());

    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    std::string dir = o.cg_root + "/run_" + std::to_string(getpid()) + "_" + std::to_string(ts.tv_nsec);
    if (mkdir(dir.c_str(), 0755) != 0) oj::die("mkdir cgroup failed: %s", std::strerror(errno));

    if (!write_file(dir + "/memory.max", o.mem_max)) oj::die("write memory.max failed: %s", std::strerror(errno));
    if (exists(dir + "/memory.swap.max")) write_file(dir + "/memory.swap.max", "0");
    if (!o.cpu_max.empty() && !write_file(dir + "/cpu.max", o.cpu_max))
        oj::die("write cpu.max failed: %s", std::strerror(errno));
    return dir;
}

volatile sig_atomic_t g_child = 0;
void forward_signal(int sig) {
    if (g_child > 0) kill(g_child, sig);
}
void on_alarm(int) {}  // 只用來打斷阻塞中的 wait4（EINTR）

}  // namespace

int main(int argc, char** argv) {
    Opts o = parse(argc, argv);

    // ---- 決定 cgroup ----
    std::string cg;
    if (o.cg_mode == "self") {
        cg = self_cgroup_dir();
        if (cg.empty() || !exists(cg + "/memory.current")) {
            std::fprintf(stderr, "ojrun: warning: no cgroup v2 memory controller at '%s'\n", cg.c_str());
            cg.clear();
        }
    } else if (o.cg_mode == "create") {
        cg = create_cgroup(o);
    }

    cpu_set_t mask;
    CPU_ZERO(&mask);
    if (sched_getaffinity(0, sizeof mask, &mask) != 0)
        for (int i = 0; i < CPU_SETSIZE; ++i) CPU_SET(i, &mask);

    // ---- 執行前的基準值 ----
    auto cpu0 = cg.empty() ? std::map<std::string, long long>{} : read_kv(cg + "/cpu.stat");
    auto ev0 = cg.empty() ? std::map<std::string, long long>{} : read_kv(cg + "/memory.events");
    CpuTimes ps0 = read_proc_stat(mask);

    int out_pipe[2], err_pipe[2];
    if (pipe2(out_pipe, O_CLOEXEC) != 0 || pipe2(err_pipe, O_CLOEXEC) != 0) oj::die("pipe failed");

    const double t_start = oj::now_ms();
    pid_t pid = fork();
    if (pid < 0) oj::die("fork failed: %s", std::strerror(errno));
    if (pid == 0) {
        // 子程式：先把自己移進新的 cgroup 再 exec，之後配置的記憶體才會算在這個 cgroup
        if (o.cg_mode == "create" && !write_file(cg + "/cgroup.procs", std::to_string(getpid()))) {
            std::fprintf(stderr, "ojrun: cannot join cgroup: %s\n", std::strerror(errno));
            _exit(126);
        }
        dup2(out_pipe[1], 1);
        dup2(err_pipe[1], 2);
        if (!o.workdir.empty() && chdir(o.workdir.c_str()) != 0) {
            std::fprintf(stderr, "ojrun: chdir %s: %s\n", o.workdir.c_str(), std::strerror(errno));
            _exit(126);
        }
        execvp(o.cmd[0], o.cmd.data());
        std::fprintf(stderr, "ojrun: exec %s: %s\n", o.cmd[0], std::strerror(errno));
        _exit(127);
    }
    g_child = pid;
    signal(SIGINT, forward_signal);
    signal(SIGTERM, forward_signal);
    struct sigaction sa {};
    sa.sa_handler = on_alarm;  // 不設 SA_RESTART，讓 SIGALRM 能打斷 wait4
    sigaction(SIGALRM, &sa, nullptr);
    close(out_pipe[1]);
    close(err_pipe[1]);

    FILE* trace = o.trace.empty() ? nullptr : std::fopen(o.trace.c_str(), "w");
    if (trace) std::fputs("t_ms,current,anon,file\n", trace);

    // ---- 等待子程式，期間轉送輸出並取樣 ----
    std::string out_buf, err_tail;
    long long progress_mb = -1;
    long long s_cur_peak = -1, s_anon_peak = -1, s_file_peak = -1, s_shmem_peak = -1, n_samples = 0;
    bool out_open = true, err_open = true, reaped = false, timed_out = false;
    int status = 0;
    rusage ru{};
    double t_end = 0;
    const bool sampling = o.sample_ms > 0 && !cg.empty();
    double next_sample = t_start;

    auto sample = [&](double now) {
        long long cur = read_num(cg + "/memory.current");
        long long anon, file, shmem;
        fast_memstat(cg + "/memory.stat", anon, file, shmem);
        s_cur_peak = std::max(s_cur_peak, cur);
        s_anon_peak = std::max(s_anon_peak, anon);
        s_file_peak = std::max(s_file_peak, file);
        s_shmem_peak = std::max(s_shmem_peak, shmem);
        ++n_samples;
        if (trace) std::fprintf(trace, "%.3f,%lld,%lld,%lld\n", now - t_start, cur, anon, file);
    };

    auto handle_err_line = [&](const std::string& line) {
        const char* key = "progress_mb=";
        if (line.compare(0, std::strlen(key), key) == 0) progress_mb = std::atoll(line.c_str() + std::strlen(key));
    };

    while (!reaped || out_open || err_open) {
        double now = oj::now_ms();
        if (sampling && !reaped && now >= next_sample) {
            sample(now);
            next_sample += o.sample_ms;
            if (next_sample < now) next_sample = now + o.sample_ms;
        }
        if (!reaped && o.timeout_ms > 0 && now - t_start > o.timeout_ms && !timed_out) {
            kill(pid, SIGKILL);
            timed_out = true;
        }
        if (!reaped) {
            pid_t w = wait4(pid, &status, WNOHANG, &ru);
            if (w == pid) {
                reaped = true;
                t_end = oj::now_ms();
            }
        }

        pollfd fds[2];
        int nfds = 0;
        if (out_open) fds[nfds++] = {out_pipe[0], POLLIN, 0};
        if (err_open) fds[nfds++] = {err_pipe[0], POLLIN, 0};

        double wait_ms = 50;
        if (sampling && !reaped) wait_ms = std::max(0.0, next_sample - oj::now_ms());
        if (reaped) wait_ms = 0;  // 子程式已結束，只需把管線讀乾
        timespec ts{static_cast<time_t>(wait_ms / 1000), static_cast<long>(std::fmod(wait_ms, 1000.0) * 1e6)};
        if (nfds == 0) {
            // 管線都關了 = 子程式正在結束。直接阻塞等，t_end 才不會因為 sleep 晚到。
            // 有逾時的話用一次性的 SIGALRM 打斷 wait4，回到迴圈開頭處理逾時。
            if (!reaped) {
                double left = o.timeout_ms - (oj::now_ms() - t_start);
                bool arm = o.timeout_ms > 0 && !timed_out && left > 0;
                if (arm) {
                    itimerval it{};
                    it.it_value.tv_sec = static_cast<time_t>(left / 1000);
                    it.it_value.tv_usec = std::min<suseconds_t>(999999, static_cast<suseconds_t>(std::fmod(left, 1000.0) * 1000) + 1);
                    setitimer(ITIMER_REAL, &it, nullptr);
                }
                pid_t w = wait4(pid, &status, 0, &ru);
                if (w == pid) {
                    reaped = true;
                    t_end = oj::now_ms();
                }
                if (arm) {
                    itimerval off{};
                    setitimer(ITIMER_REAL, &off, nullptr);
                }
            }
            continue;
        }
        int pr = ppoll(fds, nfds, &ts, nullptr);
        if (pr < 0 && errno != EINTR) break;
        if (pr <= 0) {
            if (reaped) break;  // 子程式結束且管線沒資料（孫行程可能還握著管線）
            continue;
        }
        char buf[65536];
        for (int k = 0; k < nfds; ++k) {
            if (!(fds[k].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            ssize_t n = read(fds[k].fd, buf, sizeof buf);
            bool is_out = fds[k].fd == out_pipe[0];
            if (n <= 0) {
                (is_out ? out_open : err_open) = false;
                continue;
            }
            if (is_out) {
                out_buf.append(buf, static_cast<size_t>(n));
                if (out_buf.size() > (1 << 20)) out_buf.erase(0, out_buf.size() - (1 << 16));
            } else {
                ssize_t off = 0;
                while (off < n) {
                    ssize_t w = write(2, buf + off, static_cast<size_t>(n - off));
                    if (w <= 0) break;
                    off += w;
                }
                err_tail.append(buf, static_cast<size_t>(n));
                size_t nl;
                while ((nl = err_tail.find('\n')) != std::string::npos) {
                    handle_err_line(err_tail.substr(0, nl));
                    err_tail.erase(0, nl + 1);
                }
                if (err_tail.size() > 4096) err_tail.clear();
            }
        }
    }
    if (!reaped) {
        wait4(pid, &status, 0, &ru);
        t_end = oj::now_ms();
    }
    if (trace) std::fclose(trace);

    // ---- 程式結束後立刻讀 cgroup（Docker 容器此時還活著） ----
    auto cpu1 = cg.empty() ? std::map<std::string, long long>{} : read_kv(cg + "/cpu.stat");
    auto ev1 = cg.empty() ? std::map<std::string, long long>{} : read_kv(cg + "/memory.events");
    auto ms1 = cg.empty() ? std::map<std::string, long long>{} : read_kv(cg + "/memory.stat");
    long long mem_current = cg.empty() ? -1 : read_num(cg + "/memory.current");
    long long mem_peak = cg.empty() ? -1 : read_num(cg + "/memory.peak");
    long long mem_max = cg.empty() ? -1 : read_num(cg + "/memory.max");
    CpuTimes ps1 = read_proc_stat(mask);

    if (o.cg_mode == "create" && !o.keep_cgroup) {
        for (int tries = 0; tries < 100 && rmdir(cg.c_str()) != 0 && errno == EBUSY; ++tries) oj::sleep_ms(10);
    }

    // ---- 測資自己的 JSON（stdout 最後一行非空白行） ----
    std::string prog = "null";
    {
        std::istringstream is(out_buf);
        std::string line;
        while (std::getline(is, line))
            if (!line.empty() && line[0] == '{') prog = line;
    }

    int exit_code, term_sig = 0;
    if (WIFEXITED(status)) {
        exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        term_sig = WTERMSIG(status);
        exit_code = 128 + term_sig;  // 與 shell / Docker 慣例相同：SIGKILL → 137
    } else {
        exit_code = -1;
    }

    const long hz = sysconf(_SC_CLK_TCK);
    auto tick_ms = [&](long long t) { return t * 1000.0 / static_cast<double>(hz); };
    auto us_ms = [](long long us) { return us < 0 ? -1.0 : us / 1000.0; };

    std::printf("OJRUN_PROG %s\n", prog.c_str());
    std::printf("OJRUN");
    std::printf(" cg_mode=%s", o.cg_mode.c_str());
    std::printf(" wall_ms=%.3f", t_end - t_start);
    std::printf(" exit_code=%d term_signal=%d timeout=%d", exit_code, term_sig, timed_out ? 1 : 0);
    std::printf(" ru_user_ms=%.3f ru_sys_ms=%.3f ru_maxrss_kb=%ld", oj::tv_ms(ru.ru_utime), oj::tv_ms(ru.ru_stime),
                ru.ru_maxrss);
    std::printf(" cg_usage_ms=%.3f cg_user_ms=%.3f cg_sys_ms=%.3f", us_ms(delta(cpu0, cpu1, "usage_usec")),
                us_ms(delta(cpu0, cpu1, "user_usec")), us_ms(delta(cpu0, cpu1, "system_usec")));
    std::printf(" nr_periods=%lld nr_throttled=%lld throttled_ms=%.3f", delta(cpu0, cpu1, "nr_periods"),
                delta(cpu0, cpu1, "nr_throttled"), us_ms(delta(cpu0, cpu1, "throttled_usec")));
    std::printf(" mem_max=%lld mem_current=%lld mem_peak=%lld", mem_max, mem_current, mem_peak);
    std::printf(" anon_end=%lld file_end=%lld file_dirty_end=%lld shmem_end=%lld", get(ms1, "anon"),
                get(ms1, "file"), get(ms1, "file_dirty"), get(ms1, "shmem"));
    std::printf(" s_cur_peak=%lld s_anon_peak=%lld s_file_peak=%lld s_shmem_peak=%lld n_samples=%lld", s_cur_peak,
                s_anon_peak, s_file_peak, s_shmem_peak, n_samples);
    std::printf(" oom=%lld oom_kill=%lld mem_high_events=%lld mem_max_events=%lld", delta(ev0, ev1, "oom"),
                delta(ev0, ev1, "oom_kill"), delta(ev0, ev1, "high"), delta(ev0, ev1, "max"));
    std::printf(" steal_ms=%.3f cpu_busy_ms=%.3f", (ps0.ok && ps1.ok) ? tick_ms(ps1.steal - ps0.steal) : -1.0,
                (ps0.ok && ps1.ok) ? tick_ms(ps1.busy - ps0.busy) : -1.0);
    std::printf(" progress_mb=%lld", progress_mb);
    std::printf("\n");
    std::fflush(stdout);
    return 0;
}
