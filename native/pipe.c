#include <stdint.h>
#include <unistd.h>
#include <poll.h>
#include <errno.h>

// Avoid blocking the Metal event loop while a query or an editor request is pending.
int64_t graze_read(uint8_t *dst, uint64_t size) {
    struct pollfd input = { .fd = STDIN_FILENO, .events = POLLIN };
    if (poll(&input, 1, 0) <= 0) return 0;
    ssize_t n = read(STDIN_FILENO, dst, size);
    if (n < 0 && (errno == EINTR || errno == EAGAIN)) return 0;
    return n > 0 ? n : -1;
}

#ifdef __APPLE__
#include <mach-o/dyld.h>
#include <spawn.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
extern char **environ;
#endif

// Finder launches Blood itself. Supply private pipes for the controller in
// that case. In dev and offscreen mode the controller owns the pipes.
int64_t graze_start(void) {
#ifdef __APPLE__
    if (getenv("GRAZE_OFFSCREEN")) return 0;
    char exe[PATH_MAX], resolved[PATH_MAX];
    uint32_t size = sizeof exe;
    if (_NSGetExecutablePath(exe, &size) || !realpath(exe, resolved)) return -1;
    const char suffix[] = "/Contents/MacOS/Graze";
    size_t n = strlen(resolved);
    if (n < sizeof(suffix) || strcmp(resolved+n-sizeof(suffix)+1, suffix)) return 0;
    resolved[n-strlen("/MacOS/Graze")] = 0;
    if (chdir(resolved) || chdir("Resources")) return -1;
    int events[2], frames[2];
    if (pipe(events) || pipe(frames)) return -1;
    posix_spawn_file_actions_t a;
    if (posix_spawn_file_actions_init(&a)) return -1;
    posix_spawn_file_actions_adddup2(&a, events[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&a, frames[1], STDOUT_FILENO);
    for (int i=0; i<2; ++i) {
        posix_spawn_file_actions_addclose(&a, events[i]);
        posix_spawn_file_actions_addclose(&a, frames[i]);
    }
    pid_t pid;
    char *args[] = {"./graze", "_host", NULL};
    int rc = posix_spawn(&pid, "./graze", &a, NULL, args, environ);
    posix_spawn_file_actions_destroy(&a);
    if (rc || dup2(frames[0], STDIN_FILENO)<0 || dup2(events[1], STDOUT_FILENO)<0) return -1;
    for (int i=0; i<2; ++i) { close(events[i]); close(frames[i]); }
#endif
    return 0;
}
