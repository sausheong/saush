#ifndef FS_FIX_PATH_H
#define FS_FIX_PATH_H

static inline const char *fix_path(const char *path) {
    if (path[0] == '\0')
        return ".";
    if (path[0] == '/')
        path++;
    return path;
}


#include <stdbool.h>
#include <limits.h>
#include <unistd.h>
#include <sys/stat.h>

// New fake roots on case-insensitive volumes escape ASCII capitals and
// the escape byte. SQLite, tar archives and the guest retain Linux names.
// The marker is outside data/ so older roots keep their original layout.
#define FAKE_CASE_MARKER "../.saush-case-v1"
static inline bool fake_case_enabled(int root_fd) {
    struct stat st;
    return fstatat(root_fd, FAKE_CASE_MARKER, &st, 0) == 0;
}

static inline const char *fake_encode(bool enabled, const char *path, char *buf) {
    if (!enabled)
        return path;
    size_t n = 0;
    for (; *path; path++) {
        if ((*path >= 'A' && *path <= 'Z') || *path == '~')
            buf[n++] = '~';
        buf[n++] = *path;
        if (n >= PATH_MAX)
            break; // Host syscall rejects lengths >= PATH_MAX.
    }
    buf[n] = 0;
    return buf;
}
#define fake_host_path(enabled, path) fake_encode((enabled), fix_path(path), (char[PATH_MAX + 2]){0})
static inline void fake_decode(char *path) {
    char *out = path;
    while (*path) {
        if (*path == '~' && (path[1] == '~' || (path[1] >= 'A' && path[1] <= 'Z')))
            path++;
        *out++ = *path++;
    }
    *out = 0;
}
#endif
