#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <archive.h>
#include <archive_entry.h>

#define ISH_INTERNAL
#include "fs/fake-db.h"
#include "fs/sqlutil.h"
#include "tools/fakefs.h"
#include "util/fchdir.h"
#include "misc.h"

#ifndef MAX_PATH
#define MAX_PATH 4096
#endif

// I have a weird way of error handling
#define FILL_ERR(_type, _code, _message) do { \
    err_out->line = __LINE__; \
    err_out->type = _type; \
    err_out->code = _code; \
    err_out->message = strdup(_message); \
    return false; \
} while (0)
#define ARCHIVE_ERR(archive) FILL_ERR(ERR_ARCHIVE, archive_errno(archive), archive_error_string(archive))
#define POSIX_ERR() FILL_ERR(ERR_POSIX, errno, strerror(errno))
#undef HANDLE_ERR // for sqlite
#define HANDLE_ERR(db) FILL_ERR(ERR_SQLITE, sqlite3_extended_errcode(db), sqlite3_errmsg(db))
#define CANCEL() FILL_ERR(ERR_CANCELLED, 0, "");

static bool progress_update(struct progress *p, double progress, const char *message) {
    bool cancelled = false;
    if (p && p->callback)
        p->callback(p->cookie, progress, message, &cancelled);
    return !cancelled;
}

// This isn't linked with ish which is why there's so much copy/pasted code

// I hate this code
static bool path_normalize(const char *path, char *out) {
#define ends_path(c) (c == '\0' || c == '/')
    // normalized format:
    // ( '/' path-component ) *
    while (path[0] != '\0') {
        while (path[0] == '/')
            path++;
        if (path[0] == '\0')
            break; // if the path ends with a slash
        // path points to the start of a path component
        if (path[0] == '.' && path[1] == '.' && ends_path(path[2]))
            return false; // no dotdot allowed!
        if (path[0] == '.' && ends_path(path[1])) {
            path++;
        } else {
            *out++ = '/';
            while (path[0] != '/' && path[0] != '\0')
                *out++ = *path++;
        }
    }
    *out = '\0';
    return true;
}

static const char *schema = Q(
    create table meta (id integer unique default 0, db_inode integer);
    insert into meta (db_inode) values (0);
    create table stats (inode integer primary key, stat blob);
    create table paths (path blob primary key, inode integer references stats(inode));
    create index inode_to_path on paths (inode, path);
    // no index is needed on stats, because the rows are ordered by the primary key
    pragma user_version=3;
);

bool fakefs_import(const char *archive_path, const char *fs, struct fakefsify_error *err_out, struct progress p) {
    int err = mkdir(fs, 0777);
    if (err < 0)
        POSIX_ERR();

    // make the data root dir
    char path_tmp[PATH_MAX];
    snprintf(path_tmp, sizeof(path_tmp), "%s/data", fs);
    err = mkdir(path_tmp, 0777);
    int root_fd = open(path_tmp, O_RDONLY);
    if (root_fd < 0)
        POSIX_ERR();

    // open the database
    snprintf(path_tmp, sizeof(path_tmp), "%s/meta.db", fs);
    sqlite3 *db;
    err = sqlite3_open_v2(path_tmp, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
    CHECK_ERR();
    // Probe the empty data directory directly. Simulator access checks may
    // reject a differently cased app-container path even on insensitive APFS.
    if (mkdirat(root_fd, "CaseProbe", 0700) < 0)
        POSIX_ERR();
    int second = mkdirat(root_fd, "caseprobe", 0700);
    bool escape_case = second < 0 && errno == EEXIST;
    if (second < 0 && !escape_case)
        POSIX_ERR();
    if (second == 0 && unlinkat(root_fd, "caseprobe", AT_REMOVEDIR) < 0)
        POSIX_ERR();
    if (unlinkat(root_fd, "CaseProbe", AT_REMOVEDIR) < 0)
        POSIX_ERR();
    if (escape_case) {
        int marker = openat(root_fd, FAKE_CASE_MARKER, O_CREAT | O_EXCL | O_WRONLY, 0600);
        if (marker < 0)
            POSIX_ERR();
        close(marker);
    }
    EXEC("pragma journal_mode=wal")
    EXEC("begin");
    EXEC(schema);

    // open the archive
    struct archive *archive = archive_read_new();
    if (archive == NULL)
        ARCHIVE_ERR(archive);
    archive_read_support_filter_gzip(archive);
    archive_read_support_format_tar(archive);
    if (archive_read_open_filename(archive, archive_path, 65536) != ARCHIVE_OK)
        ARCHIVE_ERR(archive);

    struct stat real_stat;
    if (stat(archive_path, &real_stat) < 0)
        POSIX_ERR();
    size_t archive_bytes = real_stat.st_size;

    sqlite3_stmt *insert_stat = PREPARE("insert into stats (stat) values (?)");
    sqlite3_stmt *insert_path = PREPARE("insert or replace into paths values (?, ?)");
    sqlite3_stmt *insert_hardlink = PREPARE("insert or replace into paths values (?, (select inode from paths where path = ? limit 1))");

    bool archive_has_root = false;

    // do actual shit
    struct archive_entry *entry;
    while ((err = archive_read_next_header(archive, &entry)) == ARCHIVE_OK) {
        char entry_path[MAX_PATH];
        if (!path_normalize(archive_entry_pathname(entry), entry_path)) {
            // Avoid pwnage
            fprintf(stderr, "warning: skipped possible path traversal %s\n", archive_entry_pathname(entry));
            continue;
        }
        if (!progress_update(&p, (double) archive_filter_bytes(archive, -1) / archive_bytes, entry_path))
            CANCEL();
        if (strcmp(entry_path, "") == 0)
            archive_has_root = true;

        const char *hardlink = archive_entry_hardlink(entry);
        if (hardlink) {
            char hardlink_path[MAX_PATH];
            if (!path_normalize(hardlink, hardlink_path)) {
                fprintf(stderr, "warning: almost pwned by hardlink %s\n", hardlink);
                continue;
            }
            if (linkat(root_fd, fake_host_path(escape_case, hardlink_path), root_fd, fake_host_path(escape_case, entry_path), 0) < 0)
                POSIX_ERR();
            sqlite3_bind_blob64(insert_hardlink, 1, entry_path, strlen(entry_path), SQLITE_TRANSIENT);
            sqlite3_bind_blob64(insert_hardlink, 2, hardlink_path, strlen(hardlink_path), SQLITE_TRANSIENT);
            STEP_RESET(insert_hardlink);
            continue;
        }

        // mkdir -p
        char *entry_path_copy = strdup(entry_path);
        char *slash = entry_path_copy;
        while ((slash = strchr(*slash ? slash + 1 : slash, '/')) != NULL) {
            *slash = '\0';
            int err = mkdirat(root_fd, fake_host_path(escape_case, entry_path_copy), 0777);
            *slash = '/';
            if (err < 0) {
                if (errno == EEXIST) continue;
                POSIX_ERR();
            }
        }
        free(entry_path_copy);

        int fd = -1;
        // first, create node
        switch (archive_entry_filetype(entry)) {
            case AE_IFREG:
            case AE_IFLNK:
            case AE_IFBLK:
            case AE_IFCHR:
            case AE_IFSOCK:
                fd = openat(root_fd, fake_host_path(escape_case, entry_path), O_WRONLY | O_CREAT | O_TRUNC, 0666);
                if (fd < 0) {
                    if (errno == EISDIR) continue; // assuming it's case insensitivity
                    POSIX_ERR();
                }
                break;

            case AE_IFDIR:
                err = mkdirat(root_fd, fake_host_path(escape_case, entry_path), 0777);
                if (err < 0 && errno != EEXIST)
                    POSIX_ERR();
                break;

            case AE_IFIFO:
                lock_fchdir(root_fd);
                err = mkfifo(fake_host_path(escape_case, entry_path), 0666);
                unlock_fchdir();
                break;
        }
        // second, fill in contents, if needed
        switch (archive_entry_filetype(entry)) {
            case AE_IFREG:
                if (archive_read_data_into_fd(archive, fd) != ARCHIVE_OK)
                    ARCHIVE_ERR(archive);
                break;

            case AE_IFLNK:
                err = (int) write(fd, archive_entry_symlink(entry), strlen(archive_entry_symlink(entry)));
                if (err < 0)
                    POSIX_ERR();
                break;

            case AE_IFDIR:
            case AE_IFBLK:
            case AE_IFCHR:
            case AE_IFSOCK:
            case AE_IFIFO:
                break;
        }
        if (fd != -1)
            close(fd);

        struct timespec times[2] = {
            // for utimes, atime is first, mtime is second
            {.tv_sec = archive_entry_atime(entry), .tv_nsec = archive_entry_atime_nsec(entry)},
            {.tv_sec = archive_entry_mtime(entry), .tv_nsec = archive_entry_mtime_nsec(entry)},
            // utimes cannot set ctime
        };
        if (!archive_entry_atime_is_set(entry))
            times[0].tv_nsec = UTIME_OMIT;
        if (!archive_entry_mtime_is_set(entry))
            times[1].tv_nsec = UTIME_OMIT;
        err = utimensat(root_fd, fake_host_path(escape_case, entry_path), times, 0);
        if (err < 0) {
            int saved = errno;
            fprintf(stderr, "Cannot set times on %s (type %o, case=%d): %s\n", entry_path, archive_entry_filetype(entry), escape_case, strerror(saved));
            errno = saved;
            POSIX_ERR();
        }

        struct ish_stat stat = {
            .mode = (uint32_t) archive_entry_mode(entry),
            .uid = (uint32_t) archive_entry_uid(entry),
            .gid = (uint32_t) archive_entry_gid(entry),
            .rdev = (uint32_t) archive_entry_rdev(entry),
        };
        sqlite3_bind_blob64(insert_stat, 1, &stat, sizeof(stat), SQLITE_TRANSIENT);
        STEP_RESET(insert_stat);
        sqlite3_bind_blob64(insert_path, 1, entry_path, strlen(entry_path), SQLITE_TRANSIENT);
        sqlite3_bind_int64(insert_path, 2, sqlite3_last_insert_rowid(db));
        STEP_RESET(insert_path);
    }
    if (err != ARCHIVE_EOF)
        ARCHIVE_ERR(archive);

    // Add a path entry for the root if it's missing
    if (!archive_has_root) {
        struct ish_stat stat = {.mode = 0755};
        sqlite3_bind_blob64(insert_stat, 1, &stat, sizeof(stat), SQLITE_TRANSIENT);
        STEP_RESET(insert_stat);
        sqlite3_bind_blob64(insert_path, 1, "", 0, SQLITE_TRANSIENT);
        sqlite3_bind_int64(insert_path, 2, sqlite3_last_insert_rowid(db));
        STEP_RESET(insert_path);
    }

    FINALIZE(insert_stat);
    FINALIZE(insert_path);
    FINALIZE(insert_hardlink);
    EXEC("commit");
    sqlite3_close(db);
    close(root_fd);

    if (archive_read_free(archive) != ARCHIVE_OK)
        ARCHIVE_ERR(archive);
    return true;
}

bool fakefs_export(const char *fs, const char *archive_path, struct fakefsify_error *err_out, struct progress p) {
    // open the archive
    struct archive *archive = archive_write_new();
    if (archive == NULL)
        ARCHIVE_ERR(archive);
    archive_write_add_filter_gzip(archive);
    archive_write_set_format_pax(archive);
    if (archive_write_open_filename(archive, archive_path) != ARCHIVE_OK)
        ARCHIVE_ERR(archive);

    // open the data root dir
    char path_tmp[PATH_MAX];
    snprintf(path_tmp, sizeof(path_tmp), "%s/data", fs);
    int root_fd = open(path_tmp, O_RDONLY);
    if (root_fd < 0)
        POSIX_ERR();

    // open the database
    snprintf(path_tmp, sizeof(path_tmp), "%s/meta.db", fs);
    sqlite3 *db;
    int err = sqlite3_open_v2(path_tmp, &db, SQLITE_OPEN_READONLY, NULL);
    CHECK_ERR();
    EXEC("begin");

    sqlite3_stmt *count_stmt = PREPARE("select count(path) from paths");
    STEP(count_stmt);
    int64_t paths_total = sqlite3_column_int64(count_stmt, 0);
    FINALIZE(count_stmt);
    int64_t paths_done = 0;
    bool escape_case = fake_case_enabled(root_fd);

    struct archive_entry_linkresolver *linkresolver = archive_entry_linkresolver_new();
    archive_entry_linkresolver_set_strategy(linkresolver, ARCHIVE_FORMAT_TAR_PAX_INTERCHANGE);

    sqlite3_stmt *query = PREPARE("select path, inode, stat from paths, stats using (inode)");
    while (STEP(query)) {
        struct archive_entry *entry = archive_entry_new();

        const char *path_in_db = sqlite3_column_blob(query, 0);
        size_t path_len = sqlite3_column_bytes(query, 0);
        char *path = malloc(path_len + 2);
        path[0] = '.';
        memcpy(path + 1, path_in_db, path_len);
        path[path_len + 1] = '\0';
        archive_entry_set_pathname(entry, path);

        if (!progress_update(&p, (double) paths_done / paths_total, path))
            CANCEL();

        archive_entry_set_ino64(entry, sqlite3_column_int64(query, 1));
        struct ish_stat stat = *(struct ish_stat *) sqlite3_column_blob(query, 2);
        archive_entry_set_mode(entry, stat.mode);
        archive_entry_set_uid(entry, stat.uid);
        archive_entry_set_gid(entry, stat.gid);
        archive_entry_set_rdev(entry, stat.rdev);

        struct stat real_stat;
        const char *host_path = fake_host_path(escape_case, path);
        if (fstatat(root_fd, host_path, &real_stat, 0) < 0) {
            if (errno == ENOENT) {
                printf("skipping %s\n", path);
                goto skip;
            }
            POSIX_ERR();
        }
        archive_entry_set_size(entry, real_stat.st_size);
#if __APPLE__
#define TIMESPEC(x) st_##x##timespec
#elif __linux__
#define TIMESPEC(x) st_##x##tim
#endif
        archive_entry_set_atime(entry, real_stat.st_atime, real_stat.TIMESPEC(a).tv_nsec);
        archive_entry_set_mtime(entry, real_stat.st_mtime, real_stat.TIMESPEC(m).tv_nsec);
        archive_entry_set_ctime(entry, real_stat.st_ctime, real_stat.TIMESPEC(c).tv_nsec);

        int fd = -1;
        S_IFMT;
        if (S_ISREG(stat.mode) || S_ISLNK(stat.mode))
            fd = openat(root_fd, host_path, O_RDONLY);
        if (S_ISLNK(stat.mode)) {
            char buf[MAX_PATH+1];
            ssize_t len = read(fd, buf, sizeof(buf)-1);
            if (len < 0)
                POSIX_ERR();
            buf[len] = '\0';
            archive_entry_set_symlink(entry, buf);
        }

        struct archive_entry *sparse;
        archive_entry_linkify(linkresolver, &entry, &sparse);
        if (entry != NULL)
            archive_write_header(archive, entry);
        if (sparse != NULL)
            archive_write_header(archive, sparse);

        if (S_ISREG(stat.mode) && archive_entry_size(entry) != 0) {
            char buf[8192];
            ssize_t len;
            while ((len = read(fd, buf, sizeof(buf))) > 0) {
                ssize_t written = archive_write_data(archive, buf, len);
                if (written < 0)
                    ARCHIVE_ERR(archive);
                if (written != len)
                    printf("uh oh\n");
            }
            if (len < 0)
                POSIX_ERR();
        }
        if (fd != -1)
            close(fd);

    skip:
        paths_done++;
        free(path);
        archive_entry_free(entry);
    }

    FINALIZE(query);
    archive_entry_linkresolver_free(linkresolver);
    sqlite3_close(db);
    close(root_fd);
    if (archive_write_close(archive) != ARCHIVE_OK)
        ARCHIVE_ERR(archive);
    archive_write_free(archive);
    return true;
}

#ifdef __APPLE__
#include <copyfile.h>
#include <sys/clonefile.h>

// The source remains a separate, exportable filesystem. Only write into the
// unpublished Debian staging directory, where guest links are plain files.
static int copy_home_file(int src, const char *from, int dst, const char *to) {
    if (clonefileat(src, from, dst, to, CLONE_NOFOLLOW) == 0)
        return 0;
    if (errno != ENOTSUP && errno != EXDEV)
        return -1;
    int input = openat(src, from, O_RDONLY | O_NOFOLLOW);
    if (input < 0)
        return -1;
    int output = openat(dst, to, O_WRONLY | O_CREAT | O_EXCL, 0600);
    int result = output < 0 ? -1 : fcopyfile(input, output, NULL, COPYFILE_DATA);
    if (output >= 0)
        close(output);
    close(input);
    return result;
}

bool fakefs_copy_home(const char *source, const char *destination) {
    sqlite3 *old = NULL, *fresh = NULL;
    sqlite3_stmt *files = NULL, *add_stat = NULL, *add_path = NULL;
    int src = -1, dst = -1;
    bool ok = false;
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/data", source);
    src = open(path, O_RDONLY | O_DIRECTORY);
    snprintf(path, sizeof(path), "%s/data", destination);
    dst = open(path, O_RDONLY | O_DIRECTORY);
    if (src < 0 || dst < 0)
        goto done;
    bool encode_src = fake_case_enabled(src), encode_dst = fake_case_enabled(dst);
    snprintf(path, sizeof(path), "%s/meta.db", source);
    if (sqlite3_open_v2(path, &old, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK)
        goto done;
    snprintf(path, sizeof(path), "%s/meta.db", destination);
    if (sqlite3_open_v2(path, &fresh, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK)
        goto done;
    // Guest paths are blobs. Sort parent directories before their children.
    if (sqlite3_prepare_v2(old, "SELECT path,stat FROM paths JOIN stats USING(inode) "
            "WHERE path >= CAST('/root/' AS BLOB) AND path < CAST('/root0' AS BLOB) ORDER BY path",
            -1, &files, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(fresh, "INSERT INTO stats(stat) VALUES(?)", -1, &add_stat, NULL) != SQLITE_OK ||
        sqlite3_prepare_v2(fresh, "INSERT INTO paths(path,inode) VALUES(?,last_insert_rowid())",
            -1, &add_path, NULL) != SQLITE_OK ||
        sqlite3_exec(fresh, "BEGIN", NULL, NULL, NULL) != SQLITE_OK)
        goto done;

    int step;
    while ((step = sqlite3_step(files)) == SQLITE_ROW) {
        const char *name = (const char *) sqlite3_column_text(files, 0);
        struct ish_stat st;
        if (!name || strlen(name) >= sizeof(path) || strlen(name) != (size_t) sqlite3_column_bytes(files, 0) ||
                strncmp(name, "/root/", 6) || !path_normalize(name, path) || strcmp(name, path) ||
                sqlite3_column_bytes(files, 1) != sizeof(st))
            goto done;
        memcpy(&st, sqlite3_column_blob(files, 1), sizeof(st));
        const char *from = fake_host_path(encode_src, name);
        const char *to = fake_host_path(encode_dst, name);
        struct stat host;
        // Keep Debian's stock login files on collisions.
        if (fstatat(dst, to, &host, AT_SYMLINK_NOFOLLOW) == 0)
            continue;
        if (errno != ENOENT)
            goto done;
        if (S_ISDIR(st.mode)) {
            if (mkdirat(dst, to, 0700) < 0)
                goto done;
        } else if (S_ISREG(st.mode) || S_ISLNK(st.mode)) {
            if (copy_home_file(src, from, dst, to) < 0)
                goto done;
        } else {
            continue; // sockets, devices and FIFOs stay in the legacy root
        }
        sqlite3_bind_blob(add_stat, 1, &st, sizeof(st), SQLITE_TRANSIENT);
        if (sqlite3_step(add_stat) != SQLITE_DONE)
            goto done;
        sqlite3_reset(add_stat);
        sqlite3_bind_blob(add_path, 1, name, sqlite3_column_bytes(files, 0), SQLITE_TRANSIENT);
        if (sqlite3_step(add_path) != SQLITE_DONE)
            goto done;
        sqlite3_reset(add_path);
    }
    ok = step == SQLITE_DONE && sqlite3_exec(fresh, "COMMIT", NULL, NULL, NULL) == SQLITE_OK;
done:
    sqlite3_finalize(files);
    sqlite3_finalize(add_stat);
    sqlite3_finalize(add_path);
    sqlite3_close(old);
    sqlite3_close(fresh);
    if (src >= 0) close(src);
    if (dst >= 0) close(dst);
    return ok;
}
#endif
