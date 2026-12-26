#include "mtp_bridge.h"

#include <libmtp.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <pthread.h>
#include <strings.h>
#include <dirent.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <uuid/uuid.h>

struct mtp_session {
    LIBMTP_mtpdevice_t *device;
};

static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;
static _Thread_local char g_last_error[1024];

static void init_once(void) {
    LIBMTP_Init();
}

static void set_error(const char *msg) {
    snprintf(g_last_error, sizeof(g_last_error), "%s", msg ? msg : "unknown error");
}

const char *mtp_last_error(void) {
    return g_last_error;
}

/* Drain the libmtp error stack into g_last_error and clear it. */
static void drain_error_stack(LIBMTP_mtpdevice_t *device) {
    if (!device) return;
    LIBMTP_error_t *err = LIBMTP_Get_Errorstack(device);
    if (err && err->error_text) {
        set_error(err->error_text);
    }
    LIBMTP_Clear_Errorstack(device);
}

static mtp_error_t map_error(LIBMTP_mtpdevice_t *device, int rc) {
    if (rc == 0) return MTP_OK;
    set_error("Device operation failed");
    drain_error_stack(device);
    const char *text = g_last_error;
    if (strcasestr(text, "cancel")) return MTP_ERR_CANCELLED;
    if (strcasestr(text, "storage") && strcasestr(text, "not found")) return MTP_ERR_STORAGE_NOT_FOUND;
    if (strcasestr(text, "permission") || strcasestr(text, "access denied") ||
        strcasestr(text, "locked")) return MTP_ERR_PERMISSION;
    if (strcasestr(text, "not initialised") || strcasestr(text, "not initialized") ||
        strcasestr(text, "device not")) return MTP_ERR_NOT_INITIALIZED;
    if (strcasestr(text, "no device") || strcasestr(text, "not found")) return MTP_ERR_NO_DEVICE;
    return MTP_ERR_GENERAL;
}

static int progress_adapter(uint64_t sent, uint64_t total, void const *data) {
    if (!data) return 0;
    mtp_progress_cb cb = ((void **)data)[0];
    void *user_data = ((void **)data)[1];
    if (!cb) return 0;
    return cb(sent, total, user_data);
}

static void copy_str(char *dst, size_t dst_size, const char *src) {
    if (!src) { dst[0] = '\0'; return; }
    snprintf(dst, dst_size, "%s", src);
}

mtp_error_t mtp_enumerate(mtp_raw_device_t **out, size_t *count) {
    pthread_once(&g_init_once, init_once);
    if (!out || !count) return MTP_ERR_INVALID_ARGUMENT;
    *out = NULL; *count = 0;
    LIBMTP_raw_device_t *raw = NULL;
    int n = 0;
    LIBMTP_error_number_t err = LIBMTP_Detect_Raw_Devices(&raw, &n);
    if (err != LIBMTP_ERROR_NONE || !raw || n <= 0) {
        set_error("no MTP devices detected");
        return MTP_ERR_NO_DEVICE;
    }
    mtp_raw_device_t *arr = calloc((size_t)n, sizeof(*arr));
    if (!arr) { free(raw); set_error("out of memory"); return MTP_ERR_GENERAL; }
    for (int i = 0; i < n; i++) {
        arr[i].bus_location = raw[i].bus_location;
        arr[i].devnum = raw[i].devnum;
        copy_str(arr[i].vendor, sizeof(arr[i].vendor), raw[i].device_entry.vendor);
        copy_str(arr[i].product, sizeof(arr[i].product), raw[i].device_entry.product);
    }
    free(raw);
    *out = arr; *count = (size_t)n;
    return MTP_OK;
}

mtp_session_t *mtp_open(uint32_t bus_location, uint8_t devnum) {
    pthread_once(&g_init_once, init_once);
    LIBMTP_raw_device_t *raw = NULL;
    int n = 0;
    if (LIBMTP_Detect_Raw_Devices(&raw, &n) != LIBMTP_ERROR_NONE || !raw) {
        set_error("no MTP devices detected");
        return NULL;
    }
    LIBMTP_raw_device_t *match = NULL;
    for (int i = 0; i < n; i++) {
        if (raw[i].bus_location == bus_location && raw[i].devnum == devnum) {
            match = &raw[i];
            break;
        }
    }
    if (!match) {
        free(raw);
        set_error("device disappeared before open");
        return NULL;
    }
    LIBMTP_mtpdevice_t *device = LIBMTP_Open_Raw_Device_Uncached(match);
    free(raw);
    if (!device) {
        set_error("failed to open device (locked, in use by another app, or not in MTP mode)");
        return NULL;
    }
    mtp_session_t *session = calloc(1, sizeof(*session));
    if (!session) {
        LIBMTP_Release_Device(device);
        set_error("out of memory");
        return NULL;
    }
    session->device = device;
    return session;
}

void mtp_close(mtp_session_t *session) {
    if (!session) return;
    if (session->device) LIBMTP_Release_Device(session->device);
    free(session);
}

mtp_error_t mtp_list_storages(mtp_session_t *session, mtp_storage_t **out, size_t *count) {
    if (!session || !session->device || !out || !count) return MTP_ERR_INVALID_ARGUMENT;
    *out = NULL; *count = 0;
    if (LIBMTP_Get_Storage(session->device, 0) != 0) {
        return map_error(session->device, -1);
    }
    size_t n = 0;
    for (LIBMTP_devicestorage_t *s = session->device->storage; s; s = s->next) n++;
    if (n == 0) { set_error("no storages"); return MTP_ERR_STORAGE_NOT_FOUND; }
    mtp_storage_t *arr = calloc(n, sizeof(*arr));
    if (!arr) { set_error("out of memory"); return MTP_ERR_GENERAL; }
    size_t i = 0;
    for (LIBMTP_devicestorage_t *s = session->device->storage; s; s = s->next, i++) {
        arr[i].id = s->id;
        arr[i].storage_type = s->StorageType;
        arr[i].access_capability = s->AccessCapability;
        arr[i].max_capacity = s->MaxCapacity;
        arr[i].free_space = s->FreeSpaceInBytes;
        copy_str(arr[i].description, sizeof(arr[i].description), s->StorageDescription);
        copy_str(arr[i].volume_identifier, sizeof(arr[i].volume_identifier), s->VolumeIdentifier);
    }
    *out = arr; *count = n;
    return MTP_OK;
}

static int valid_name(const char *name) {
    return name && *name && !strchr(name, '/') && strcmp(name, ".") && strcmp(name, "..")
        && strlen(name) < sizeof(((mtp_entry_t *)0)->name);
}

static int valid_id(uint32_t id) { return id && id != UINT32_MAX; }

mtp_error_t mtp_list(mtp_session_t *session, uint32_t storage_id, uint32_t parent_id,
                     mtp_entry_t **out, size_t *count) {
    if (!session || !session->device || !out || !count || !storage_id || !parent_id)
        return MTP_ERR_INVALID_ARGUMENT;
    *out = NULL;
    *count = 0;
    // Get_Files_And_Folders silently skips objects when metadata lookup fails.
    uint32_t *ids = NULL;
    LIBMTP_Clear_Errorstack(session->device);
    int n = LIBMTP_Get_Children(session->device, storage_id, parent_id, &ids);
    if (n <= 0) { free(ids); return map_error(session->device, n); }
    mtp_entry_t *arr = calloc((size_t)n, sizeof(*arr));
    if (!arr) { free(ids); set_error("out of memory"); return MTP_ERR_GENERAL; }
    for (int i = 0; i < n; i++) {
        LIBMTP_file_t *f = LIBMTP_Get_Filemetadata(session->device, ids[i]);
        if (!f || !valid_id(ids[i]) || f->item_id != ids[i] || !valid_name(f->filename)
            || f->storage_id != storage_id || (f->parent_id != parent_id &&
                !(parent_id == UINT32_MAX && f->parent_id == 0))) {
            if (f) LIBMTP_destroy_file_t(f);
            free(arr);
            free(ids);
            set_error("Incomplete or invalid device listing");
            return MTP_ERR_GENERAL;
        }
        arr[i].item_id = f->item_id;
        arr[i].parent_id = parent_id;
        arr[i].storage_id = f->storage_id;
        copy_str(arr[i].name, sizeof(arr[i].name), f->filename);
        arr[i].size = f->filesize;
        arr[i].modified_unix = (int64_t)f->modificationdate;
        arr[i].is_folder = (f->filetype == LIBMTP_FILETYPE_FOLDER);
        arr[i].filetype = (int)f->filetype;
        LIBMTP_destroy_file_t(f);
    }
    free(ids);
    *out = arr;
    *count = (size_t)n;
    return MTP_OK;
}

mtp_error_t mtp_download(mtp_session_t *session, uint32_t item_id, const char *local_path,
                         mtp_progress_cb cb, void *user_data) {
    if (!session || !session->device || !local_path || !valid_id(item_id)) return MTP_ERR_INVALID_ARGUMENT;
    int fd = open(local_path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) { set_error(strerror(errno)); return MTP_ERR_GENERAL; }
    void *args[2] = { (void *)cb, user_data };
    int rc = LIBMTP_Get_File_To_File_Descriptor(session->device, item_id, fd,
                                     cb ? progress_adapter : NULL, cb ? (void const *)args : NULL);
    mtp_error_t result = map_error(session->device, rc);
    if (close(fd) && result == MTP_OK) { set_error(strerror(errno)); return MTP_ERR_GENERAL; }
    return result;
}

static mtp_error_t lookup(mtp_session_t *s, uint32_t storage, uint32_t parent,
                          const char *name, uint32_t *id) {
    *id = 0;
    if (!valid_name(name)) return MTP_ERR_INVALID_ARGUMENT;
    mtp_entry_t *entries = NULL;
    size_t count = 0;
    mtp_error_t result = mtp_list(s, storage, parent, &entries, &count);
    if (result != MTP_OK) return result;
    for (size_t i = 0; i < count; ++i) {
        if (strcasecmp(entries[i].name, name)) continue;
        if (*id) { result = MTP_ERR_NAME_EXISTS; break; }
        *id = entries[i].item_id;
    }
    free(entries);
    return result;
}

static mtp_error_t create_device_folder(mtp_session_t *session, const char *name,
                                        uint32_t storage_id, uint32_t parent_id,
                                        uint32_t *folder_id) {
    char *mutable_name = strdup(name);
    if (!mutable_name) { set_error("out of memory"); return MTP_ERR_GENERAL; }
    *folder_id = LIBMTP_Create_Folder(session->device, mutable_name, parent_id, storage_id);
    free(mutable_name);
    if (!valid_id(*folder_id)) return map_error(session->device, -1);
    return MTP_OK;
}

static int source_changed(int fd, const struct stat *before) {
    struct stat after;
    return fstat(fd, &after) || after.st_size != before->st_size ||
           after.st_mtimespec.tv_sec != before->st_mtimespec.tv_sec ||
           after.st_mtimespec.tv_nsec != before->st_mtimespec.tv_nsec;
}

static mtp_error_t upload_tree_at(mtp_session_t *s, int dirfd, const char *path, const char *name,
                               uint32_t storage, uint32_t parent, int folder,
                               mtp_progress_cb cb, void *data, uint32_t *created) {
    if (cb && cb(0, 0, data)) return MTP_ERR_CANCELLED;
    uint32_t existing;
    mtp_error_t result = lookup(s, storage, parent, name, &existing);
    if (result != MTP_OK) return result;
    if (existing) return MTP_ERR_NAME_EXISTS;
    int fd = openat(dirfd, path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | (folder ? O_DIRECTORY : 0));
    if (fd < 0) { set_error(strerror(errno)); return MTP_ERR_GENERAL; }
    struct stat st;
    if (fstat(fd, &st) || !(folder ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode))) {
        close(fd);
        set_error("Unsupported local file or symbolic link");
        return MTP_ERR_INVALID_ARGUMENT;
    }
    if (folder) {
        DIR *dir = fdopendir(fd);
        if (!dir) { close(fd); set_error("Cannot open folder"); return MTP_ERR_GENERAL; }
        result = create_device_folder(s, name, storage, parent, created);
        while (result == MTP_OK) {
            errno = 0;
            struct dirent *entry = readdir(dir);
            if (!entry) {
                if (errno) { set_error(strerror(errno)); result = MTP_ERR_GENERAL; }
                break;
            }
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            struct stat child_stat;
            if (fstatat(fd, entry->d_name, &child_stat, AT_SYMLINK_NOFOLLOW) ||
                !(S_ISDIR(child_stat.st_mode) || S_ISREG(child_stat.st_mode))) {
                set_error("Unreadable folder entry, symbolic link or unsupported file");
                result = MTP_ERR_GENERAL;
                break;
            }
            uint32_t child;
            result = upload_tree_at(s, fd, entry->d_name, entry->d_name, storage, *created,
                                    S_ISDIR(child_stat.st_mode), cb, data, &child);
        }
        if (result == MTP_OK && source_changed(fd, &st)) {
            set_error("Folder changed during upload");
            result = MTP_ERR_GENERAL;
        }
        closedir(dir);
    } else {
        LIBMTP_file_t *file = LIBMTP_new_file_t();
        if (!file || !(file->filename = strdup(name))) {
            if (file) LIBMTP_destroy_file_t(file);
            close(fd);
            set_error("out of memory");
            return MTP_ERR_GENERAL;
        }
        file->parent_id = parent;
        file->storage_id = storage;
        file->filesize = (uint64_t)st.st_size;
        file->modificationdate = st.st_mtime;
        file->filetype = LIBMTP_FILETYPE_UNKNOWN;
        void *args[2] = { (void *)cb, data };
        result = map_error(s->device, LIBMTP_Send_File_From_File_Descriptor(s->device, fd, file,
                           cb ? progress_adapter : NULL, cb ? args : NULL));
        *created = file->item_id;
        LIBMTP_destroy_file_t(file);
        if (result == MTP_OK && source_changed(fd, &st)) {
            set_error("Source changed during upload");
            result = MTP_ERR_GENERAL;
        }
        close(fd);
    }
    if (result != MTP_OK) return result;
    LIBMTP_file_t *meta = LIBMTP_Get_Filemetadata(s->device, *created);
    if (!valid_id(*created) || !meta || meta->item_id != *created || !meta->filename || strcmp(meta->filename, name) || meta->storage_id != storage ||
        (meta->parent_id != parent && !(parent == UINT32_MAX && !meta->parent_id)) ||
        (meta->filetype == LIBMTP_FILETYPE_FOLDER) != folder ||
        (!folder && meta->filesize != (uint64_t)st.st_size)) {
        set_error("Could not verify uploaded item");
        result = MTP_ERR_GENERAL;
    }
    if (meta) LIBMTP_destroy_file_t(meta);
    return result;
}

static mtp_error_t upload(mtp_session_t *s, const char *path, uint32_t storage, uint32_t parent,
                          mtp_progress_cb cb, void *data, int *exists, int overwrite, int folder) {
    if (!s || !s->device || !path) return MTP_ERR_INVALID_ARGUMENT;
    if (exists) *exists = 0;
    const char *slash = strrchr(path, '/');
    const char *name = slash ? slash + 1 : path;
    uint32_t original, created;
    mtp_error_t result = lookup(s, storage, parent, name, &original);
    if (result != MTP_OK) return result;
    if (!original) return upload_tree_at(s, AT_FDCWD, path, name, storage, parent, folder, cb, data, &created);
    if (!overwrite) {
        if (!exists) return MTP_ERR_NAME_EXISTS;
        *exists = 1;
        return MTP_OK;
    }
    // MTP has no atomic swap. Upload first and retain the original even on success.
    uuid_t uuid;
    uuid_string_t token;
    uuid_generate(uuid);
    uuid_unparse(uuid, token);
    const char incoming_prefix[] = "Android File Transfer Revamped Incoming ";
    const char backup_prefix[] = "Android File Transfer Revamped Backup ";
    char temporary[sizeof(incoming_prefix) + sizeof(token) - 1];
    char backup[sizeof(backup_prefix) + sizeof(token) - 1];
    snprintf(temporary, sizeof(temporary), "%s%s", incoming_prefix, token);
    snprintf(backup, sizeof(backup), "%s%s", backup_prefix, token);
    result = upload_tree_at(s, AT_FDCWD, path, temporary, storage, parent, folder, cb, data, &created);
    if (result != MTP_OK) return result;
    if (cb && cb(0, 0, data)) return MTP_ERR_CANCELLED;
    uint32_t current;
    result = lookup(s, storage, parent, name, &current);
    if (result != MTP_OK || current != original || created == original) return MTP_ERR_NAME_EXISTS;
    result = mtp_rename(s, original, backup);
    if (result != MTP_OK) return result;
    result = mtp_rename(s, created, name);
    if (result != MTP_OK) {
        char reason[sizeof(g_last_error)];
        copy_str(reason, sizeof(reason), g_last_error);
        mtp_rename(s, original, name);
        set_error(reason);
    }
    return result;
}

mtp_error_t mtp_upload(mtp_session_t *s, const char *path, uint32_t storage, uint32_t parent,
                       mtp_progress_cb cb, void *data, int *exists, int overwrite) {
    return upload(s, path, storage, parent, cb, data, exists, overwrite, 0);
}

mtp_error_t mtp_upload_folder(mtp_session_t *s, const char *path, uint32_t storage, uint32_t parent,
                              mtp_progress_cb cb, void *data, int *exists, int overwrite) {
    return upload(s, path, storage, parent, cb, data, exists, overwrite, 1);
}

mtp_error_t mtp_create_folder(mtp_session_t *session, const char *name,
                              uint32_t storage_id, uint32_t parent_id) {
    if (!session || !session->device || !name || !*name) return MTP_ERR_INVALID_ARGUMENT;
    uint32_t folder_id;
    mtp_error_t result = lookup(session, storage_id, parent_id, name, &folder_id);
    if (result != MTP_OK) return result;
    if (folder_id) return MTP_ERR_NAME_EXISTS;
    return create_device_folder(session, name, storage_id, parent_id, &folder_id);
}

mtp_error_t mtp_delete(mtp_session_t *session, uint32_t item_id) {
    if (!session || !session->device || !valid_id(item_id)) return MTP_ERR_INVALID_ARGUMENT;
    int rc = LIBMTP_Delete_Object(session->device, item_id);
    return map_error(session->device, rc);
}

mtp_error_t mtp_rename(mtp_session_t *session, uint32_t item_id, const char *new_name) {
    if (!session || !session->device || !valid_id(item_id) || !valid_name(new_name)) return MTP_ERR_INVALID_ARGUMENT;
    /* Fetch metadata to learn whether this is a folder. */
    LIBMTP_file_t *meta = LIBMTP_Get_Filemetadata(session->device, item_id);
    if (!meta) return map_error(session->device, -1);
    uint32_t existing;
    mtp_error_t check = lookup(session, meta->storage_id, meta->parent_id ? meta->parent_id : UINT32_MAX,
                               new_name, &existing);
    if (check != MTP_OK || (existing && existing != item_id)) {
        LIBMTP_destroy_file_t(meta);
        return check != MTP_OK ? check : MTP_ERR_NAME_EXISTS;
    }
    int rc;
    if (meta->filetype == LIBMTP_FILETYPE_FOLDER) {
        LIBMTP_folder_t *folder = LIBMTP_new_folder_t();
        if (!folder) { LIBMTP_destroy_file_t(meta); set_error("out of memory"); return MTP_ERR_GENERAL; }
        folder->folder_id = item_id;
        folder->parent_id = meta->parent_id;
        folder->storage_id = meta->storage_id;
        folder->name = strdup(meta->filename ? meta->filename : "");
        rc = LIBMTP_Set_Folder_Name(session->device, folder, new_name);
        LIBMTP_destroy_folder_t(folder);
    } else {
        rc = LIBMTP_Set_File_Name(session->device, meta, new_name);
    }
    LIBMTP_destroy_file_t(meta);
    if (rc) return map_error(session->device, rc);
    // Some devices silently rewrite names even when the rename succeeds.
    meta = LIBMTP_Get_Filemetadata(session->device, item_id);
    int matched = meta && meta->filename && !strcmp(meta->filename, new_name);
    if (meta) LIBMTP_destroy_file_t(meta);
    if (!matched) { set_error("Could not verify renamed item"); return MTP_ERR_GENERAL; }
    return MTP_OK;
}

void mtp_free_devices(mtp_raw_device_t *devices) { free(devices); }
void mtp_free_storages(mtp_storage_t *storages) { free(storages); }
void mtp_free_entries(mtp_entry_t *entries) { free(entries); }
