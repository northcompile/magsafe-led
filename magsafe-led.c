// magsafe-led: controls the MagSafe LED through the SMC key ACLC and shows what Claude Code is doing.
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <notify.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define STATE_FILE "/Library/Application Support/MagsafeLED/state"
#define RUN_DIR "/var/run/magsafe-led"
#define NOTIFY_CHANGED "local.magsafe-led.changed"
#define NOTIFY_BLINK "local.magsafe-led.blink"
#define NOTIFY_BLINK_STOP "local.magsafe-led.blink-stop"
#define CHECK_SECONDS 3
// The light melody for "Claude has finished": a fast string of fairy lights.
// One character is 230 ms, 10 seconds in all: G = green, O = orange, . = off.
// The LED needs about 215 ms for every change and ignores commands during that time
// (measured on 120 fps videos), so faster steps lose flashes. It also skips
// a color that follows another one without a pause.
#define MELODY_STEP_MS 230
static const char MELODY[] =
    "G.O.G.O.G.O." // even lights
    "G.G.O.O." // pairs
    "G.O.G.O.G.O." // even lights
    "G.O.GGGGGG."; // finale: a long green, done
// For the color style: about 2 seconds with the pause before it, then the LED stays green.
static const char MELODY_SHORT[] = "G.O.G.O.";

enum { LED_SYSTEM = 0, LED_OFF = 1, LED_GREEN = 3, LED_ORANGE = 4 };
enum { SMC_READ = 5, SMC_WRITE = 6, SMC_KEYINFO = 9 };
#define KEY_ACLC 0x41434C43u // "ACLC"

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpu, gpu, mem; } limits;
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t data32;
    uint8_t bytes[32];
} SMCParam;
_Static_assert(sizeof(SMCParam) == 80, "unexpected SMC struct layout");

static io_connect_t smc;
static io_connect_t power_root;

static bool smc_open(void) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return false;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &smc);
    IOObjectRelease(service);
    return kr == KERN_SUCCESS;
}

static bool smc_call(SMCParam *in, SMCParam *out) {
    size_t size = sizeof *out;
    memset(out, 0, sizeof *out);
    return IOConnectCallStructMethod(smc, 2, in, sizeof *in, out, &size) == KERN_SUCCESS && out->result == 0;
}

static bool led_supported(void) {
    SMCParam in = {.key = KEY_ACLC, .command = SMC_KEYINFO}, out;
    return smc_call(&in, &out) && out.info.size == 1;
}

static int led_read(void) {
    SMCParam in = {.key = KEY_ACLC, .info.size = 1, .command = SMC_READ}, out;
    return smc_call(&in, &out) ? out.bytes[0] : -1;
}

static bool led_write(uint8_t value) {
    SMCParam in = {.key = KEY_ACLC, .info.size = 1, .command = SMC_WRITE, .bytes = {value}}, out;
    return smc_call(&in, &out);
}

// The state file starts with the letter of the chosen style:
//   c (color): green, and orange while Claude works
//   d (dark):  always off, plays MELODY when Claude has finished
// Letters after it are options of the color style:
//   o: LED off while Claude is not open
//   m: plays MELODY_SHORT between orange and green
// The last letter can be q: the user quit the app, macOS controls the LED until the app opens again.
typedef enum { STYLE_COLOR = 'c', STYLE_DARK = 'd' } LEDStyle;
typedef struct { LEDStyle style; bool off_when_closed, melody, quit; } Settings;

static Settings settings_read(void) {
    char buf[8] = "";
    int fd = open(STATE_FILE, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    if (fd >= 0) {
        (void)!read(fd, buf, sizeof buf - 1);
        close(fd);
    }
    Settings s = {.style = (LEDStyle)buf[0]};
    if (s.style != STYLE_COLOR && s.style != STYLE_DARK) {
        s.style = buf[2] == '2' ? STYLE_COLOR : STYLE_DARK; // format of earlier versions
        return s;
    }
    for (char *p = buf + 1; *p == 'o' || *p == 'm' || *p == 'q'; p++) {
        if (*p == 'o') s.off_when_closed = true;
        else if (*p == 'm') s.melody = true;
        else s.quit = true;
    }
    return s;
}

// RUN_DIR holds one file per working Claude session, its content is the pid of Claude.
// macOS empties /var/run at boot.
static bool claude_working(void) {
    DIR *dir = opendir(RUN_DIR);
    if (!dir) return false;
    bool working = false;
    for (struct dirent *e; (e = readdir(dir));) {
        if (e->d_name[0] == '.') continue;
        char buf[16] = "";
        int fd = openat(dirfd(dir), e->d_name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) continue;
        (void)!read(fd, buf, sizeof buf - 1);
        close(fd);
        pid_t pid = atoi(buf);
        if (pid > 0 && kill(pid, 0) != 0 && errno == ESRCH)
            unlinkat(dirfd(dir), e->d_name, 0); // Claude quit or crashed without a hook
        else
            working = true;
    }
    closedir(dir);
    return working;
}

// The desktop app is .../MacOS/Claude. The command-line tool is .../MacOS/claude
// or a file in .../claude/versions/.
static bool is_app(const char *path) {
    const char *name = strrchr(path, '/');
    return name && !strcmp(name + 1, "Claude");
}

static bool is_cli(const char *path) {
    const char *name = strrchr(path, '/');
    return (name && !strcmp(name + 1, "claude")) || strstr(path, "/claude/versions/");
}

// True for the desktop app and for a claude that the user opened in a terminal.
// Claude Code leaves background processes behind for up to hours after it quits. They have
// no terminal, or a virtual one and another claude as their parent (launchd if that one is gone).
static bool is_claude(pid_t pid) {
    char path[PROC_PIDPATHINFO_MAXSIZE];
    struct proc_bsdinfo info;
    if (pid <= 0 || proc_pidpath(pid, path, sizeof path) <= 0) return false;
    if (is_app(path)) return true;
    if (!is_cli(path) || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info) return false;
    if (info.e_tdev == (uint32_t)-1 || info.pbi_ppid <= 1) return false;
    return proc_pidpath((pid_t)info.pbi_ppid, path, sizeof path) <= 0 || !is_cli(path);
}

static bool claude_open(void) {
    static pid_t found, pids[16384];
    if (is_claude(found)) return true; // still running, no need to search
    int count = proc_listallpids(pids, sizeof pids);
    for (int i = 0; i < count; i++) {
        if (is_claude(pids[i])) {
            found = pids[i];
            return true;
        }
    }
    found = 0;
    return false;
}

static uint8_t wanted_led(void) {
    Settings s = settings_read();
    if (s.quit) return LED_SYSTEM;
    if (s.style == STYLE_DARK) return LED_OFF;
    if (claude_working()) return LED_ORANGE;
    return s.off_when_closed && !claude_open() ? LED_OFF : LED_GREEN;
}

static int applied = -1; // last value written by apply()
static dispatch_source_t blink_timer; // NULL when not blinking

static void apply(void) {
    static bool failed;
    if (blink_timer) return; // blink_stop() applies the style
    uint8_t value = wanted_led();
    if (value == LED_SYSTEM && applied == LED_SYSTEM) return; // macOS has it, leave it alone
    bool ok = led_write(value);
    applied = ok ? value : -1;
    if (!ok && !failed) fprintf(stderr, "cannot write the LED key\n");
    failed = !ok;
}

static void blink_stop(void) {
    if (!blink_timer) return;
    dispatch_source_cancel(blink_timer);
    dispatch_release(blink_timer);
    blink_timer = NULL;
    apply();
}

static void blink(void) {
    blink_stop(); // a new signal starts over
    Settings s = settings_read();
    if (s.quit) return;
    __block const char *note = s.style == STYLE_COLOR ? MELODY_SHORT : MELODY;
    __block bool pause = applied != LED_OFF; // the LED would skip a color that follows another one
    blink_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue());
    dispatch_source_set_timer(blink_timer, dispatch_time(DISPATCH_TIME_NOW, 0), MELODY_STEP_MS * NSEC_PER_MSEC, 0);
    dispatch_source_set_event_handler(blink_timer, ^{
        if (pause) {
            pause = false;
            led_write(LED_OFF);
            return;
        }
        if (!*note) {
            blink_stop();
            return;
        }
        led_write(*note == 'G' ? LED_GREEN : *note == 'O' ? LED_ORANGE : LED_OFF);
        note++;
    });
    dispatch_resume(blink_timer);
}

static void on_power(void *ctx, io_service_t service, natural_t type, void *arg) {
    (void)ctx; (void)service;
    switch (type) {
    case kIOMessageCanSystemSleep:
        IOAllowPowerChange(power_root, (long)arg);
        break;
    case kIOMessageSystemWillSleep:
        blink_stop();
        apply();
        IOAllowPowerChange(power_root, (long)arg);
        break;
    case kIOMessageSystemHasPoweredOn:
        apply();
        break;
    }
}

static void watch_signal(int sig) {
    signal(sig, SIG_IGN);
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sig, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(s, ^{
        led_write(LED_SYSTEM); // hand the LED back to macOS
        _exit(0);
    });
    dispatch_resume(s);
}

static int run_daemon(void) {
    if (geteuid() != 0) {
        fprintf(stderr, "daemon must run as root\n");
        return 1;
    }
    // The hooks run as the user who owns the state file and write here.
    struct stat st;
    mkdir(RUN_DIR, 0755);
    if (lstat(STATE_FILE, &st) == 0) lchown(RUN_DIR, st.st_uid, st.st_gid);

    dispatch_queue_t q = dispatch_get_main_queue();
    watch_signal(SIGTERM);
    watch_signal(SIGINT);

    int token;
    notify_register_dispatch(NOTIFY_CHANGED, &token, q, ^(int t) { (void)t; apply(); });
    notify_register_dispatch(NOTIFY_BLINK, &token, q, ^(int t) { (void)t; blink(); });
    notify_register_dispatch(NOTIFY_BLINK_STOP, &token, q, ^(int t) { (void)t; blink_stop(); });
    // Cable plugged or unplugged, charging state changed.
    notify_register_dispatch("com.apple.system.powersources.source", &token, q, ^(int t) { (void)t; apply(); });
    notify_register_dispatch("com.apple.system.powersources", &token, q, ^(int t) { (void)t; apply(); });

    IONotificationPortRef port;
    io_object_t notifier;
    power_root = IORegisterForSystemPower(NULL, &port, on_power, &notifier);
    if (power_root) IONotificationPortSetDispatchQueue(port, q);

    // Fallback for changes nobody announces.
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), CHECK_SECONDS * NSEC_PER_SEC, NSEC_PER_SEC);
    dispatch_source_set_event_handler(timer, ^{
        if (blink_timer) return;
        uint8_t value = wanted_led();
        // While macOS controls the LED, the key may hold any value.
        if (value != applied || (value != LED_SYSTEM && led_read() != value)) apply();
    });
    dispatch_resume(timer);

    apply();
    dispatch_main();
}

static int set_style(const char *name) {
    bool color = !strcmp(name, "color");
    if (!color && strcmp(name, "dark")) {
        fprintf(stderr, "styles: color | dark\n");
        return 1;
    }
    int fd = open(STATE_FILE, O_WRONLY | O_NOFOLLOW);
    // Only the first letter: what follows are the options of the color style.
    if (fd < 0 || write(fd, color ? "c" : "d", 1) != 1) {
        perror("cannot save the style (is the service installed?)");
        if (fd >= 0) close(fd);
        return 1;
    }
    close(fd);
    notify_post(NOTIFY_BLINK_STOP);
    notify_post(NOTIFY_CHANGED);
    return 0;
}

// Hooks run through a shell, so Claude is the first ancestor that is not one.
static pid_t claude_pid(void) {
    pid_t pid = getppid();
    struct proc_bsdinfo info;
    while (pid > 1 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info) {
        size_t len = strlen(info.pbi_comm);
        if (len < 2 || strcmp(info.pbi_comm + len - 2, "sh")) return pid;
        pid = (pid_t)info.pbi_ppid;
    }
    return 0; // unknown
}

// Reads the hook's JSON from stdin. Quotes inside JSON strings are escaped,
// so the pattern cannot come from the text of a prompt.
static void read_session_id(char *id, size_t size) {
    static char json[65536];
    char rest[4096];
    size_t used = 0;
    ssize_t n;
    snprintf(id, size, "unknown");
    if (isatty(STDIN_FILENO)) return;
    while (used < sizeof json - 1 && (n = read(STDIN_FILENO, json + used, sizeof json - 1 - used)) > 0)
        used += (size_t)n;
    while (read(STDIN_FILENO, rest, sizeof rest) > 0) {} // let the writer finish
    char *p = strstr(json, "\"session_id\"");
    if (!p) return;
    p += strlen("\"session_id\"");
    p += strspn(p, " :");
    if (*p++ != '"') return;
    size_t len = strspn(p, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_");
    if (len > 0 && len < size) snprintf(id, size, "%.*s", (int)len, p);
}

// start: a session works; stop: it finished its answer; end: it was interrupted, failed or closed.
static int claude_event(const char *event) {
    char id[128], path[256];
    read_session_id(id, sizeof id);
    snprintf(path, sizeof path, RUN_DIR "/%s", id);
    if (!strcmp(event, "claude-start")) {
        bool new_turn = access(path, F_OK) != 0;
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0644);
        if (fd < 0) return 1;
        dprintf(fd, "%d\n", claude_pid());
        close(fd);
        if (new_turn) notify_post(NOTIFY_BLINK_STOP); // the user is back, no need to blink on
    } else {
        unlink(path);
        Settings s = settings_read();
        // The color style stays orange until the last session is done.
        bool melody = s.style == STYLE_DARK || (s.melody && !claude_working());
        if (melody && !strcmp(event, "claude-stop")) notify_post(NOTIFY_BLINK);
    }
    notify_post(NOTIFY_CHANGED);
    return 0;
}

static int print_status(void) {
    int v = led_read();
    const char *name = v == LED_SYSTEM ? "controlled by macOS" : v == LED_OFF ? "off"
                     : v == LED_GREEN ? "green" : v == LED_ORANGE ? "orange" : "other";
    Settings s = settings_read();
    printf("style: %s%s\nLED:   %s (%d)\n", s.style == STYLE_COLOR ? "color" : "dark",
           s.quit ? " (not active until the app is opened)" : "", name, v);
    return v < 0;
}

int main(int argc, char **argv) {
    const char *cmd = argc == 2 ? argv[1] : "";
    if (argc == 3 && !strcmp(argv[1], "style")) return set_style(argv[2]);
    if (!strcmp(cmd, "claude-start") || !strcmp(cmd, "claude-stop") || !strcmp(cmd, "claude-end"))
        return claude_event(cmd);
    if (!strcmp(cmd, "blink")) return notify_post(NOTIFY_BLINK) != NOTIFY_STATUS_OK;
    bool daemon = !strcmp(cmd, "daemon");
    if (!daemon && strcmp(cmd, "status")) {
        fprintf(stderr, "usage: magsafe-led status | style color|dark | blink\n");
        return 2;
    }
    if (!smc_open() || !led_supported()) {
        fprintf(stderr, "this Mac has no controllable MagSafe LED\n");
        return 1;
    }
    return daemon ? run_daemon() : print_status();
}
