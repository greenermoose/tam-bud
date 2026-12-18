#ifndef TAM_LOOK_H
#define TAM_LOOK_H

#include <stddef.h>
#include <stdio.h>

#define TAM_HARDWARE_FEATURE_MAX 256
#define TAM_HARDWARE_STR 128
#define TAM_HARDWARE_UNAVAIL_MAX 32
#define TAM_HARDWARE_DEV_MAX 16

struct tam_hw_gpu_info {
    char card[32];
    char driver[64];
    int connected;
};

struct tam_hardware_report {
    char architecture[TAM_HARDWARE_STR];

    int cpu_ok;
    char vendor[TAM_HARDWARE_STR];
    char brand[TAM_HARDWARE_STR];
    char codename[TAM_HARDWARE_STR];
    int family;
    int model;
    int stepping;
    int cores;
    int logical_cpus;
    char features[TAM_HARDWARE_FEATURE_MAX][TAM_HARDWARE_STR];
    size_t feature_count;

    int caches_ok;
    int l1d_kb;
    int l1i_kb;
    int l2_kb;
    int l3_kb;

    int dmi_any;
    char sys_vendor[TAM_HARDWARE_STR];
    char product_name[TAM_HARDWARE_STR];
    char product_family[TAM_HARDWARE_STR];
    char board_name[TAM_HARDWARE_STR];
    char board_vendor[TAM_HARDWARE_STR];
    char bios_vendor[TAM_HARDWARE_STR];
    char bios_version[TAM_HARDWARE_STR];

    int storage_count;
    int storage_internal_count;
    int storage_removable_count;
    char storage_devices[TAM_HARDWARE_DEV_MAX][32];

    int net_count;
    int net_wifi_count;
    int net_eth_count;
    int has_forcedeth;
    char net_interfaces[TAM_HARDWARE_DEV_MAX][32];

    long mem_total_mib;
    long swap_total_mib;

    struct tam_hw_gpu_info gpus[TAM_HARDWARE_DEV_MAX];
    size_t gpu_count;
    int has_nouveau;
    int nouveau_atomic;
    int nouveau_atomic_unreadable;
    int nouveau_atomic_requested;
    char nouveau_atomic_source[32];
    int has_nv50_9400m;

    int is_apple;
    int has_applesmc;
    int has_mbpfan;
    int has_hid_apple;
    int hid_apple_fnmode;
    int has_kbd_backlight;
    char display_backlight[TAM_HARDWARE_STR];
    int has_bcm4360;
    int has_bcm4331;
    int has_bcm4322;

    char unavailable[TAM_HARDWARE_UNAVAIL_MAX][TAM_HARDWARE_STR];
    size_t unavailable_count;
};

const char *tam_hardware_sysfs_root(void);
int tam_hardware_probe(struct tam_hardware_report *out);
void tam_hardware_format_human(FILE *out, const struct tam_hardware_report *r);
int tam_hardware_format_json_inline(FILE *out, const struct tam_hardware_report *r);
int tam_hardware_format_json(FILE *out, const struct tam_hardware_report *r);

int cmd_look(int n, char **args);

#endif /* TAM_LOOK_H */
