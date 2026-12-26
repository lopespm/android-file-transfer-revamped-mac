#ifndef MTP_BRIDGE_H
#define MTP_BRIDGE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opaque handle to one open MTP session. One handle per device; libmtp is
   not thread-safe, so callers must serialise all calls on a handle. */
typedef struct mtp_session mtp_session_t;

/* Progress callback: sent/total bytes. Return non-zero to cancel. */
typedef int (*mtp_progress_cb)(uint64_t sent, uint64_t total, void *user_data);

/* Error codes returned by every mtp_* function. MTP_OK == 0. */
typedef enum {
    MTP_OK = 0,
    MTP_ERR_NO_DEVICE,
    MTP_ERR_OPEN_FAILED,
    MTP_ERR_NOT_INITIALIZED,
    MTP_ERR_STORAGE_NOT_FOUND,
    MTP_ERR_PERMISSION,
    MTP_ERR_CANCELLED,
    MTP_ERR_NAME_EXISTS,
    MTP_ERR_GENERAL,
    MTP_ERR_INVALID_ARGUMENT
} mtp_error_t;

/* One detected raw device (USB bus/device numbers). */
typedef struct {
    uint32_t bus_location;
    uint8_t devnum;
    char vendor[128];
    char product[128];
} mtp_raw_device_t;

/* One storage on an open session. */
typedef struct {
    uint32_t id;
    uint16_t storage_type;
    uint16_t access_capability;
    uint64_t max_capacity;
    uint64_t free_space;
    char description[256];
    char volume_identifier[256];
} mtp_storage_t;

/* One file or folder entry. */
typedef struct {
    uint32_t item_id;
    uint32_t parent_id;
    uint32_t storage_id;
    char name[1024];
    uint64_t size;
    int64_t modified_unix; /* 0 if unknown */
    int is_folder;
    int filetype; /* LIBMTP_filetype_t value */
} mtp_entry_t;

/* Enumerate raw MTP devices. On success returns MTP_OK and fills *out
   (caller frees with mtp_free_devices). */
mtp_error_t mtp_enumerate(mtp_raw_device_t **out, size_t *count);

/* Open a session for the raw device at (bus_location, devnum).
   Returns NULL on failure; use mtp_last_error() for the reason. */
mtp_session_t *mtp_open(uint32_t bus_location, uint8_t devnum);

/* Close and release a session. Safe on NULL. */
void mtp_close(mtp_session_t *session);

/* List storages on an open session. Caller frees with mtp_free_storages. */
mtp_error_t mtp_list_storages(mtp_session_t *session, mtp_storage_t **out, size_t *count);

/* List children of parent_id (0xFFFFFFFF = storage root) on storage_id.
   Caller frees with mtp_free_entries. */
mtp_error_t mtp_list(mtp_session_t *session, uint32_t storage_id, uint32_t parent_id,
                     mtp_entry_t **out, size_t *count);

/* Download item_id to local_path. cb may be NULL. */
mtp_error_t mtp_download(mtp_session_t *session, uint32_t item_id, const char *local_path,
                         mtp_progress_cb cb, void *user_data);

/* Upload local_path into parent_id on storage_id. If name_exists is non-NULL
   and the destination name already exists, *name_exists is set and MTP_OK
   is returned without transferring (caller decides Replace/Skip). When
   overwrite is non-zero, the old entry is retained as an Android File Transfer Revamped Backup after
   the incoming item has been uploaded and checked. */
mtp_error_t mtp_upload(mtp_session_t *session, const char *local_path,
                       uint32_t storage_id, uint32_t parent_id,
                       mtp_progress_cb cb, void *user_data, int *name_exists,
                       int overwrite);

/* Upload the local directory at local_path (recursively) into parent_id on
   storage_id. Same name_exists/overwrite semantics as mtp_upload. */
mtp_error_t mtp_upload_folder(mtp_session_t *session, const char *local_path,
                              uint32_t storage_id, uint32_t parent_id,
                              mtp_progress_cb cb, void *user_data, int *name_exists,
                              int overwrite);

/* Create a folder named name under parent_id on storage_id. */
mtp_error_t mtp_create_folder(mtp_session_t *session, const char *name,
                              uint32_t storage_id, uint32_t parent_id);

/* Delete item_id (file or folder). */
mtp_error_t mtp_delete(mtp_session_t *session, uint32_t item_id);

/* Rename item_id to new_name. */
mtp_error_t mtp_rename(mtp_session_t *session, uint32_t item_id, const char *new_name);

/* Last error text for the calling thread (raw libmtp text; log only,
   never show to users). */
const char *mtp_last_error(void);

/* Free helpers. */
void mtp_free_devices(mtp_raw_device_t *devices);
void mtp_free_storages(mtp_storage_t *storages);
void mtp_free_entries(mtp_entry_t *entries);

#ifdef __cplusplus
}
#endif

#endif /* MTP_BRIDGE_H */
