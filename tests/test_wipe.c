/* Unit tests for src/wipe.c without touching live storage devices. */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "../src/wipe.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

static void test_nvme_status_requires_action_and_global_data_erased(void)
{
    struct {
        uint16_t bits;
        uint32_t action;
        bool want;
    } cases[] = {
        { 0x0101, 2, true },
        { 0x0001, 2, false },
        { 0x0101, 4, false },
        { 0x0100, 2, false },
        { 0x0103, 2, false },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        uint8_t log[512];
        memset(log, 0, sizeof(log));
        log[0] = 0xff; log[1] = 0xff; /* progress = 65535 */
        log[2] = (uint8_t)(cases[i].bits & 0xff);
        log[3] = (uint8_t)(cases[i].bits >> 8);
        log[4] = (uint8_t)(cases[i].action & 0xff);
        wipe_status_t st;
        assert(wipe_nvme_parse_status(log, &st) == 0);
        assert(st.success == cases[i].want);
    }
}

static void test_nvme_namespace_scope_refused(void)
{
    uint32_t active[1024];
    memset(active, 0, sizeof(active));
    active[0] = 1;
    active[1] = 2;
    uint32_t visible[1] = { 1 };
    char err[256] = "";
    assert(wipe_nvme_validate_namespaces(active, visible, 1, err, sizeof(err)) != 0);
    assert(strstr(err, "namespace scope") != NULL);

    uint32_t visible2[2] = { 1, 2 };
    assert(wipe_nvme_validate_namespaces(active, visible2, 2, err, sizeof(err)) == 0);
}

static void test_ata_descriptor_and_sanitize_status(void)
{
    uint8_t sense[22] = {
        0x72, 1, 0, 0x1d, 0, 0, 0, 14,
        9, 12, 1, 0, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0x50
    };
    uint8_t desc[14];
    char err[256] = "";
    assert(wipe_ata_descriptor(sense, sizeof(sense), desc, err, sizeof(err)) == 0);
    assert(memcmp(desc, sense + 8, 14) == 0);

    /* Truncated sense must fail */
    assert(wipe_ata_descriptor(sense, sizeof(sense) - 1, desc, err, sizeof(err)) != 0);

    wipe_status_t st;
    wipe_ata_parse_status(desc, &st);
    assert(st.success == true);
    assert(st.idle == true);
}

static void test_ata_start_args_overwrite_and_block(void)
{
    wipe_profile_t p;
    memset(&p, 0, sizeof(p));
    snprintf(p.method, sizeof(p.method), "ata-overwrite");
    p.passes = 3;
    p.pattern = 0x12345678u;
    uint8_t feat = 0;
    uint16_t sc = 0;
    uint64_t lba = 0;
    wipe_build_ata_start_args(&p, &feat, &sc, &lba);
    assert(feat == 0x14);
    assert(sc == 3);
    assert(lba == 0x4f5712345678ULL);

    snprintf(p.method, sizeof(p.method), "ata-block");
    wipe_build_ata_start_args(&p, &feat, &sc, &lba);
    assert(feat == 0x12);
    assert(sc == 0);
    assert(lba == 0x426b4572ULL);
}

static void test_missing_profile_blocks_drive(void)
{
    wipe_identity_t id;
    memset(&id, 0, sizeof(id));
    snprintf(id.model, sizeof(id.model), "fixture");
    snprintf(id.serial, sizeof(id.serial), "123");
    snprintf(id.firmware, sizeof(id.firmware), "1");
    snprintf(id.media, sizeof(id.media), "ssd");
    id.capacity = 512;
    char err[256] = "";
    assert(wipe_profile_find(NULL, 0, WIPE_PROTO_NVME, &id, WIPE_SUPP_NVME_BLOCK,
                             err, sizeof(err)) == NULL);
    assert(strstr(err, "lack a reviewed profile") != NULL);
}

static void write_file_str(const char *path, const char *s)
{
    FILE *f = fopen(path, "wb");
    assert(f != NULL);
    fputs(s, f);
    fclose(f);
}

static void test_native_ata_sysfs_inventory(void)
{
    char tmpl[] = "/tmp/tam-wipe-sys-XXXXXX";
    char *root = mkdtemp(tmpl);
    assert(root != NULL);

    char cmd[1024];
    snprintf(cmd, sizeof(cmd),
             "mkdir -p '%s/bus/pci' '%s/devices/pci0000:00/0000:00:01.0/ata1/ata_port/ata1' "
             "'%s/devices/pci0000:00/0000:00:01.0/ata1/host0/target0:0:0/0:0:0:0/block/sda' "
             "'%s/class/ata_port' '%s/class/block'",
             root, root, root, root, root);
    assert(system(cmd) == 0);

    char p1[512], p2[512];
    snprintf(p1, sizeof(p1), "%s/devices/pci0000:00/0000:00:01.0/ata1/host0/target0:0:0/0:0:0:0/block/sda/removable", root);
    write_file_str(p1, "0\n");

    snprintf(p1, sizeof(p1), "%s/bus/pci", root);
    snprintf(p2, sizeof(p2), "%s/devices/pci0000:00/0000:00:01.0/subsystem", root);
    assert(symlink(p1, p2) == 0);

    snprintf(p1, sizeof(p1), "%s/devices/pci0000:00/0000:00:01.0/ata1/ata_port/ata1", root);
    snprintf(p2, sizeof(p2), "%s/class/ata_port/ata1", root);
    assert(symlink(p1, p2) == 0);

    snprintf(p1, sizeof(p1), "%s/devices/pci0000:00/0000:00:01.0/ata1/host0/target0:0:0/0:0:0:0/block/sda", root);
    snprintf(p2, sizeof(p2), "%s/class/block/sda", root);
    assert(symlink(p1, p2) == 0);

    wipe_target_t targets[8];
    size_t count = 0;
    assert(wipe_inventory_from_sys(root, targets, 8, &count) == 0);
    assert(count == 1);
    assert(targets[0].protocol == WIPE_PROTO_ATA);
    assert(targets[0].disk_count == 1);
    assert(targets[0].reason[0] == '\0');

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", root);
    assert(system(cmd) == 0);
}

static void test_inventory_path_length(void)
{
    char root[] = "/tmp/tam-wipe-long-XXXXXX";
    assert(mkdtemp(root) != NULL);

    char path[520];
    int len = snprintf(path, sizeof(path), "%s/class", root);
    assert(len > 0);
    assert(mkdir(path, 0700) == 0);
    strcat(path, "/block");
    assert(mkdir(path, 0700) == 0);
    char link[64];
    assert(snprintf(link, sizeof(link), "%s/sda", path) < (int)sizeof(link));

    len = snprintf(path, sizeof(path), "%s/", root);
    memset(path + len, 'a', 240);
    len += 240;
    path[len] = '\0';
    assert(mkdir(path, 0700) == 0);
    path[len++] = '/';
    memset(path + len, 'b', 511 - len);
    path[511] = '\0';
    assert(mkdir(path, 0700) == 0);
    assert(symlink(path, link) == 0);

    wipe_target_t target;
    size_t count = 0;
    assert(wipe_inventory_from_sys(root, &target, 1, &count) == 0);
    assert(count == 1 && strcmp(target.disks[0], path) == 0);

    path[511] = 'b';
    path[512] = '\0';
    assert(mkdir(path, 0700) == 0);
    assert(unlink(link) == 0);
    assert(symlink(path, link) == 0);
    assert(wipe_inventory_from_sys(root, &target, 1, &count) == -1);
    assert(errno == ENAMETOOLONG && count == 0);

    char cmd[96];
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", root);
    assert(system(cmd) == 0);
}

static void test_protected_and_mounted_block_target(void)
{
    char tmpl[] = "/tmp/tam-wipe-idle-XXXXXX";
    char *disk = mkdtemp(tmpl);
    assert(disk != NULL);

    wipe_target_t target;
    memset(&target, 0, sizeof(target));
    target.protocol = WIPE_PROTO_ATA;
    snprintf(target.disks[0], sizeof(target.disks[0]), "%s", disk);
    target.disk_count = 1;

    char prot[1][512];
    snprintf(prot[0], sizeof(prot[0]), "%s", disk);
    char err[256] = "";
    assert(wipe_check_idle_with_swaps(&target, NULL, 0, (const char (*)[512])prot, 1, NULL, NULL, err, sizeof(err)) != 0);
    assert(strstr(err, "protected") != NULL);

    char holders[512], devfile[512];
    snprintf(holders, sizeof(holders), "%s/holders", disk);
    assert(mkdir(holders, 0700) == 0);
    snprintf(devfile, sizeof(devfile), "%s/dev", disk);
    write_file_str(devfile, "8:0\n");

    wipe_mount_t m;
    memset(&m, 0, sizeof(m));
    m.id = 1;
    snprintf(m.dev, sizeof(m.dev), "8:0");
    snprintf(m.path, sizeof(m.path), "/mnt/unsafe");
    assert(wipe_check_idle_with_swaps(&target, &m, 1, NULL, 0, NULL, NULL, err, sizeof(err)) != 0);
    assert(strstr(err, "mounted") != NULL);

    char cmd[600];
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", disk);
    assert(system(cmd) == 0);
}

typedef struct {
    const char **answers;
    size_t count;
    size_t idx;
} mock_prompt_t;

static char *mock_prompt_fn(const char *label, bool empty, void *ctx, char *buf, size_t cap)
{
    (void)label;
    mock_prompt_t *mp = (mock_prompt_t *)ctx;
    if (mp->idx >= mp->count) return NULL;
    const char *ans = mp->answers[mp->idx++];
    if (!empty && ans[0] == '\0') return NULL;
    snprintf(buf, cap, "%s", ans);
    return buf;
}

static void test_publish_atomic_and_validate_certificate(void)
{
    char tmpl[] = "/tmp/tam-wipe-val-XXXXXX";
    char *dir = mkdtemp(tmpl);
    assert(dir != NULL);

    char p[512];
    snprintf(p, sizeof(p), "%s/attempt.json", dir);
    write_file_str(p,
        "{\"schema\": 1, \"profile_sha256\": \"fixture\", \"id\": \"abc\", \"started\": \"01\", "
        "\"asset\": \"laptop\", \"source\": \"reuse\", \"classification\": \"unknown\", "
        "\"location\": \"station\", \"operator\": \"operator\", \"organization\": \"org\", "
        "\"contact\": \"operator@example.test\", "
        "\"drive\": {\"model\": \"model\", \"serial\": \"serial\", \"capacity\": 512, "
        "\"media\": \"ssd\", \"firmware\": \"1\"}, "
        "\"profile\": {\"id\": \"profile\", \"approved_by\": \"reviewer\", \"method\": \"nvme-block\", "
        "\"vendor\": \"manufacturer\", \"ieee_clause\": \"fixture\", \"vendor_evidence\": \"fixture\"}}\n");
    snprintf(p, sizeof(p), "%s/submission-intent.json", dir);
    write_file_str(p, "{\"time\": \"02\"}\n");
    snprintf(p, sizeof(p), "%s/submitted.json", dir);
    write_file_str(p, "{\"time\": \"03\"}\n");
    snprintf(p, sizeof(p), "%s/verified.json", dir);
    write_file_str(p, "{\"id\": \"abc\", \"time\": \"04\", \"status\": {\"success\": true}}\n");

    int dfd = open(dir, O_RDONLY | O_DIRECTORY);
    assert(dfd >= 0);

    /* Defer validation */
    const char *defer_ans[] = { "" };
    mock_prompt_t mp1 = { defer_ans, 1, 0 };
    char outcome[64] = "", err[256] = "";
    assert(wipe_validate_dir(dfd, "fixture", mock_prompt_fn, &mp1,
                             outcome, sizeof(outcome), err, sizeof(err)) == 0);
    assert(strcmp(outcome, "verified, validation pending") == 0);

    /* Accept validation -> certificate generated */
    const char *acc_ans[] = { "ACCEPT", "reviewer", "checked", "reuse", "reviewer@example.test" };
    mock_prompt_t mp2 = { acc_ans, 5, 0 };
    assert(wipe_validate_dir(dfd, "fixture", mock_prompt_fn, &mp2,
                             outcome, sizeof(outcome), err, sizeof(err)) == 0);
    assert(strcmp(outcome, "accepted") == 0);

    /* Second publish must fail without overwriting */
    assert(wipe_publish_result(dfd, "{}", "other", err, sizeof(err)) != 0);

    snprintf(p, sizeof(p), "%s/result/certificate.txt", dir);
    FILE *f = fopen(p, "rb");
    assert(f != NULL);
    char cert[4096];
    size_t n = fread(cert, 1, sizeof(cert) - 1, f);
    cert[n] = '\0';
    fclose(f);
    assert(strstr(cert, "Method: Purge") != NULL);
    assert(strstr(cert, "Serial: serial") != NULL);

    close(dfd);
    char cmd[600];
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", dir);
    assert(system(cmd) == 0);
}

static void test_interrupted_attempt_cannot_generate_certificate(void)
{
    char tmpl[] = "/tmp/tam-wipe-int-XXXXXX";
    char *dir = mkdtemp(tmpl);
    assert(dir != NULL);

    char p[512];
    snprintf(p, sizeof(p), "%s/attempt.json", dir);
    write_file_str(p, "{\"schema\": 1, \"profile_sha256\": \"fixture\"}\n");

    int dfd = open(dir, O_RDONLY | O_DIRECTORY);
    assert(dfd >= 0);
    const char *rev_ans[] = { "REVIEWED", "Reviewer", "findings" };
    mock_prompt_t mp = { rev_ans, 3, 0 };
    char outcome[64] = "", err[256] = "";
    assert(wipe_validate_dir(dfd, "fixture", mock_prompt_fn, &mp,
                             outcome, sizeof(outcome), err, sizeof(err)) == 0);
    assert(strcmp(outcome, "reviewed-indeterminate") == 0);

    struct stat st;
    snprintf(p, sizeof(p), "%s/result", dir);
    assert(stat(p, &st) != 0);
    snprintf(p, sizeof(p), "%s/reviewed.json", dir);
    assert(stat(p, &st) == 0);

    close(dfd);
    char cmd[600];
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", dir);
    assert(system(cmd) == 0);
}

int main(void)
{
    test_nvme_status_requires_action_and_global_data_erased();
    test_nvme_namespace_scope_refused();
    test_ata_descriptor_and_sanitize_status();
    test_ata_start_args_overwrite_and_block();
    test_missing_profile_blocks_drive();
    test_native_ata_sysfs_inventory();
    test_inventory_path_length();
    test_protected_and_mounted_block_target();
    test_publish_atomic_and_validate_certificate();
    test_interrupted_attempt_cannot_generate_certificate();
    puts("test_wipe: all tests passed");
    return 0;
}
