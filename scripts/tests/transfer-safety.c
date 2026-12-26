// Exercise the production bridge with a deterministic MTP device. No USB I/O.
#define LIBMTP_Get_Children mock_children
#define LIBMTP_Get_Filemetadata mock_metadata
#define LIBMTP_Send_File_From_File_Descriptor mock_send
#define LIBMTP_Set_File_Name mock_rename
#define LIBMTP_Delete_Object mock_delete
#define LIBMTP_Create_Folder mock_folder
#define LIBMTP_Get_File_To_File_Descriptor mock_download
#include "mtp_bridge.c"
#include <assert.h>

static char names[3][1024];
static int sends, renames, missing_metadata, fail_send, fail_commit, wrong_size;
static LIBMTP_mtpdevice_t device;
static mtp_session_t session = { &device };

int mock_children(LIBMTP_mtpdevice_t *d, uint32_t storage, uint32_t parent, uint32_t **ids) {
    assert(storage == 1 && parent == UINT32_MAX);
    *ids = malloc(2 * sizeof(uint32_t));
    (*ids)[0] = 1;
    (*ids)[1] = 2;
    return names[2][0] ? 2 : 1;
}

LIBMTP_file_t *mock_metadata(LIBMTP_mtpdevice_t *d, uint32_t id) {
    if (missing_metadata == id) return NULL;
    LIBMTP_file_t *meta = LIBMTP_new_file_t();
    meta->storage_id = 1;
    meta->item_id = id;
    meta->filename = strdup(names[id]);
    meta->filetype = LIBMTP_FILETYPE_UNKNOWN;
    meta->filesize = wrong_size ? 2 : 3;
    return meta;
}

int mock_send(LIBMTP_mtpdevice_t *d, int fd, LIBMTP_file_t *file, LIBMTP_progressfunc_t cb, const void *data) {
    sends++;
    char bytes[3];
    assert(read(fd, bytes, 3) == 3 && !memcmp(bytes, "new", 3));
    assert(!strcmp(names[1], "photo"));
    if (fail_send) return -1;
    file->item_id = 2;
    strcpy(names[2], file->filename);
    return 0;
}

int mock_rename(LIBMTP_mtpdevice_t *d, LIBMTP_file_t *file, const char *name) {
    renames++;
    if (fail_commit && file->item_id == 2) return -1;
    strcpy(names[file->item_id], name);
    return 0;
}

int mock_delete(LIBMTP_mtpdevice_t *d, uint32_t id) { abort(); }
int mock_download(LIBMTP_mtpdevice_t *d, uint32_t id, int fd, LIBMTP_progressfunc_t cb, const void *data) { abort(); }
uint32_t mock_folder(LIBMTP_mtpdevice_t *d, char *name, uint32_t parent, uint32_t storage) { return 3; }
static int cancel(uint64_t sent, uint64_t total, void *data) { return 1; }

int main(void) {
    uint32_t root = UINT32_MAX;
    strcpy(names[1], "photo");
    int fd = open("photo", O_CREAT | O_WRONLY | O_EXCL, 0600);
    assert(fd >= 0 && write(fd, "new", 3) == 3 && !close(fd));
    assert(mtp_delete(&session, 0) != MTP_OK && mtp_delete(&session, root) != MTP_OK);
    assert(mtp_download(&session, 1, "photo", NULL, NULL) != MTP_OK);
    assert(!symlink("photo", "link"));
    assert(mtp_download(&session, 1, "link", NULL, NULL) != MTP_OK);
    assert(mtp_upload(&session, "link", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    assert(!mkdir("folder", 0700) && !symlink("..", "folder/loop"));
    assert(mtp_upload_folder(&session, "folder", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    int exists = 0;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, &exists, 0) == MTP_OK && exists);
    assert(mtp_upload(&session, "photo", 1, root, cancel, NULL, NULL, 1) == MTP_ERR_CANCELLED);
    strcpy(names[2], "other");
    missing_metadata = 2;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    assert(!sends && !renames);
    names[2][0] = 0;
    missing_metadata = 0;
    fail_send = 1;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    fail_send = 0;
    wrong_size = 1;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    assert(!renames && !strcmp(names[1], "photo"));
    names[2][0] = 0;
    wrong_size = 0;
    fail_commit = 1;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, NULL, 1) != MTP_OK);
    assert(renames == 3 && !strcmp(names[1], "photo"));
    names[2][0] = 0;
    fail_commit = 0;
    assert(mtp_upload(&session, "photo", 1, root, NULL, NULL, NULL, 1) == MTP_OK);
    const char backup_prefix[] = "Android File Transfer Revamped Backup ";
    assert(!strncmp(names[1], backup_prefix, sizeof(backup_prefix) - 1) && !strcmp(names[2], "photo"));
    puts("Native transfer safety checks passed.");
}
