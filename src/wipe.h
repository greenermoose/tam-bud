#ifndef TAM_WIPE_H
#define TAM_WIPE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* CLI entry point for `tam wipe`. */
int tam_cmd_wipe(int argc, char **argv);

/* --- Structured types and testable helpers (used by tests/test_wipe.c) --- */

typedef enum {
    WIPE_PROTO_UNKNOWN = 0,
    WIPE_PROTO_NVME,
    WIPE_PROTO_ATA,
    WIPE_PROTO_EXTERNAL
} wipe_proto_t;

typedef struct {
    int id;
    char dev[32];
    char root[256];
    char path[512];
    char flags[256];
    char kind[64];
    char options[512];
} wipe_mount_t;

typedef struct {
    wipe_proto_t protocol;
    char disks[16][512];
    size_t disk_count;
    char controller[512];
    bool has_controller;
    char reason[256];
} wipe_target_t;

typedef struct {
    char id[128];
    char approved_by[256];
    char vendor[256];
    char model[256];
    char firmware[256];
    char media[32];
    char method[32];
    wipe_proto_t protocol;
    char ieee_clause[256];
    char vendor_evidence[512];
    char coverage[512];
    uint64_t capacity;
    uint64_t deadline_seconds;
    unsigned int passes;
    uint32_t pattern;
    bool has_passes;
    bool has_pattern;
} wipe_profile_t;

typedef struct {
    char model[128];
    char serial[128];
    char firmware[64];
    char media[32];
    uint64_t capacity;
    uint32_t namespaces[64];
    size_t ns_count;
} wipe_identity_t;

typedef struct {
    uint16_t progress;
    uint16_t raw;
    uint32_t action;
    char registers_hex[32];
    bool running;
    bool failed;
    bool success;
    bool idle;
} wipe_status_t;

typedef struct {
    unsigned int warning;
    uint64_t media_errors;
    uint64_t error_log_entries;
    char registers_hex[32];
    bool is_nvme;
} wipe_health_t;

typedef struct {
    char asset[256];
    char source[256];
    char classification[256];
    char operator_name[256];
    char organization[256];
    char location[256];
    char contact[256];
} wipe_metadata_t;

/* Pure/mockable helpers for unit testing */
int wipe_nvme_parse_status(const uint8_t log[512], wipe_status_t *out);
int wipe_ata_descriptor(const uint8_t *sense, size_t sense_len,
                        uint8_t out_desc[14], char *err, size_t err_cap);
void wipe_ata_parse_status(const uint8_t desc[14], wipe_status_t *out);
void wipe_build_ata_start_args(const wipe_profile_t *profile,
                               uint8_t *out_feature,
                               uint16_t *out_sector_count,
                               uint64_t *out_lba);
int wipe_nvme_validate_namespaces(const uint32_t active[1024],
                                  const uint32_t *visible_nsids,
                                  size_t visible_count,
                                  char *err, size_t err_cap);
const wipe_profile_t *wipe_profile_find(const wipe_profile_t *profiles,
                                        size_t count,
                                        wipe_proto_t protocol,
                                        const wipe_identity_t *id,
                                        unsigned int supported_mask,
                                        char *err, size_t err_cap);
int wipe_inventory_from_sys(const char *sys_root,
                            wipe_target_t *out, size_t max_out,
                            size_t *out_count);
int wipe_check_idle_with_swaps(const wipe_target_t *target,
                               const wipe_mount_t *mounts, size_t mount_count,
                               const char (*protected_disks)[512],
                               size_t protected_count,
                               const char *swaps_path,
                               const char *sys_root,
                               char *err, size_t err_cap);
int wipe_publish_result(int dir_fd, const char *record_json,
                        const char *certificate, char *err, size_t err_cap);
int wipe_validate_dir(int dir_fd, const char *approval_digest,
                      char *(*prompt_fn)(const char *label, bool empty, void *ctx,
                                         char *buf, size_t cap),
                      void *prompt_ctx,
                      char *outcome, size_t outcome_cap,
                      char *err, size_t err_cap);

#define WIPE_SUPP_NVME_BLOCK    (1u << 0)
#define WIPE_SUPP_ATA_BLOCK     (1u << 1)
#define WIPE_SUPP_ATA_OVERWRITE (1u << 2)

#endif /* TAM_WIPE_H */
