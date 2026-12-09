#include "fs/proc.h"
#include "fs/proc/ish.h"
#include "kernel/errno.h"
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

const char *proc_ish_version = "";
char **(*get_all_defaults_keys)(void);
char *(*get_friendly_name)(const char *name);
char *(*get_underlying_name)(const char *name);
bool (*get_user_default)(const char *name, char **buffer, size_t *size);
bool (*set_user_default)(const char *name, char *buffer, size_t size);
bool (*remove_user_default)(const char *name);
char *(*get_documents_directory)(void);

static int proc_ish_show_colors(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    proc_printf(buf,
                "\x1B[30m" "Saush" "\x1B[39m "
                "\x1B[31m" "Saush" "\x1B[39m "
                "\x1B[32m" "Saush" "\x1B[39m "
                "\x1B[33m" "Saush" "\x1B[39m "
                "\x1B[34m" "Saush" "\x1B[39m "
                "\x1B[35m" "Saush" "\x1B[39m "
                "\x1B[36m" "Saush" "\x1B[39m "
                "\x1B[37m" "Saush" "\x1B[39m" "\n\x1B[7m"
                "\x1B[40m" "Saush" "\x1B[39m "
                "\x1B[41m" "Saush" "\x1B[39m "
                "\x1B[42m" "Saush" "\x1B[39m "
                "\x1B[43m" "Saush" "\x1B[39m "
                "\x1B[44m" "Saush" "\x1B[39m "
                "\x1B[45m" "Saush" "\x1B[39m "
                "\x1B[46m" "Saush" "\x1B[39m "
                "\x1B[47m" "Saush" "\x1B[39m" "\x1B[0m\x1B[1m\n"
                "\x1B[90m" "Saush" "\x1B[39m "
                "\x1B[91m" "Saush" "\x1B[39m "
                "\x1B[92m" "Saush" "\x1B[39m "
                "\x1B[93m" "Saush" "\x1B[39m "
                "\x1B[94m" "Saush" "\x1B[39m "
                "\x1B[95m" "Saush" "\x1B[39m "
                "\x1B[96m" "Saush" "\x1B[39m "
                "\x1B[97m" "Saush" "\x1B[39m" "\n\x1B[7m"
                "\x1B[100m" "Saush" "\x1B[39m "
                "\x1B[101m" "Saush" "\x1B[39m "
                "\x1B[102m" "Saush" "\x1B[39m "
                "\x1B[103m" "Saush" "\x1B[39m "
                "\x1B[104m" "Saush" "\x1B[39m "
                "\x1B[105m" "Saush" "\x1B[39m "
                "\x1B[106m" "Saush" "\x1B[39m "
                "\x1B[107m" "Saush" "\x1B[39m" "\x1B[0m\n"
                );
    return 0;
}

static int proc_ish_show_documents(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    if (get_documents_directory == NULL) {
        proc_printf(buf, "\n");
        return 0;
    }
    char *directory = get_documents_directory();
    proc_printf(buf, "%s\n", directory);
    free(directory);
    return 0;
}

static void proc_ish_defaults_getname(struct proc_entry *entry, char *buf) {
    strcpy(buf, entry->name);
}

static int proc_ish_defaults_readlink(struct proc_entry *entry, char *buf) {
    char *name = get_underlying_name(entry->name);
    sprintf(buf, "../.defaults/%s", name);
    free(name);
    return 0;
}

static int proc_ish_underlying_defaults_show(struct proc_entry *entry, struct proc_data *data) {
    size_t size;
    char *buffer;
    if (get_user_default == NULL || !get_user_default(entry->name, &buffer, &size))
        return _EIO;
    proc_buf_append(data, buffer, size);
    free(buffer);
    return 0;
}

static int proc_ish_underlying_defaults_update(struct proc_entry *entry, struct proc_data *data) {
    if (set_user_default == NULL || !set_user_default(entry->name, data->data, data->size))
        return _EIO;
    return 0;
}

static int proc_ish_underlying_defaults_unlink(struct proc_entry *entry) {
    return (remove_user_default != NULL && remove_user_default(entry->name)) ? 0 : _EIO;
}

static int proc_ish_defaults_unlink(struct proc_entry *entry) {
    char *name = get_underlying_name(entry->name);
    int err = remove_user_default(name) ? 0 : _EIO;
    free(name);
    return err;
}

struct proc_dir_entry proc_ish_underlying_defaults_fd = { NULL,
    .getname = proc_ish_defaults_getname,
    .show = proc_ish_underlying_defaults_show,
    .update = proc_ish_underlying_defaults_update,
    .unlink = proc_ish_underlying_defaults_unlink,
};
struct proc_dir_entry proc_ish_defaults_fd = { NULL, S_IFLNK,
    .getname = proc_ish_defaults_getname,
    .readlink = proc_ish_defaults_readlink,
    .unlink = proc_ish_defaults_unlink,
};

static void get_child_names(struct proc_entry *entry, unsigned long index) {
    if (index == 0 || entry->child_names == NULL) {
        if (entry->child_names != NULL)
            free_string_array(entry->child_names);
        if (get_all_defaults_keys == NULL) {
            entry->child_names = NULL;
        } else {
            entry->child_names = get_all_defaults_keys();
        }
    }
}

static bool proc_ish_underlying_defaults_readdir(struct proc_entry *entry, unsigned long *index, struct proc_entry *next_entry) {
    get_child_names(entry, *index);
    if (entry->child_names == NULL || entry->child_names[*index] == NULL)
        return false;
    next_entry->meta = &proc_ish_underlying_defaults_fd;
    next_entry->name = strdup(entry->child_names[*index]);
    (*index)++;
    return true;
}

static bool proc_ish_defaults_readdir(struct proc_entry *entry, unsigned long *index, struct proc_entry *next_entry) {
    get_child_names(entry, *index);
    char *friendly_name;
    do {
        const char *name = NULL;
        if (entry->child_names != NULL) {
            name = entry->child_names[*index];
        }
        if (name == NULL)
            return false;
        friendly_name = get_friendly_name(name);
        (*index)++;
    } while (friendly_name == NULL);
    next_entry->meta = &proc_ish_defaults_fd;
    next_entry->name = friendly_name;
    return true;
}

static int proc_ish_show_version(struct proc_entry *UNUSED(entry), struct proc_data *buf) {
    proc_printf(buf, "%s\n", proc_ish_version);
    return 0;
}

int (*get_hand_settings)(char **buffer, size_t *size);

static int proc_ish_hand_settings(struct proc_entry *UNUSED(entry), struct proc_data *data) {
    char *json = NULL;
    size_t size = 0;
    int err = get_hand_settings ? get_hand_settings(&json, &size) : 0;
    if (size)
        proc_buf_append(data, json, size);
    free(json);
    return err;
}

int (*transfer_ios_file)(bool pick, const char *path);

static ssize_t proc_transfer_file(struct proc_entry *entry, struct proc_data *data, off_t offset) {
    if (!transfer_ios_file)
        return _ENODEV;
    if (offset || !data->size || data->size >= 4096 || memchr(data->data, 0, data->size))
        return _EINVAL;
    char *path = strndup(data->data, data->size);
    if (!path)
        return _ENOMEM;
    int err = transfer_ios_file(strcmp(entry->meta->name, "pick-file") == 0, path);
    free(path);
    return err < 0 ? err : (ssize_t) data->size;
}

struct proc_children proc_ish_children = PROC_CHILDREN({
    {"pick-file", S_IFREG | 0200, .pwrite = proc_transfer_file},
    {"share-file", S_IFREG | 0200, .pwrite = proc_transfer_file},
    {"hand-settings", S_IFREG | 0400, .show = proc_ish_hand_settings},
    {"colors", .show = proc_ish_show_colors},
    {".defaults", S_IFDIR, .readdir = proc_ish_underlying_defaults_readdir},
    {"defaults", S_IFDIR, .readdir = proc_ish_defaults_readdir},
    {"documents", .show = proc_ish_show_documents},
    {"version", .show = proc_ish_show_version},
});
