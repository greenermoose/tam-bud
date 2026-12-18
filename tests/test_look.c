#define _POSIX_C_SOURCE 200809L

#include "../src/look.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void write_str(const char *path, const char *s)
{
    FILE *f = fopen(path, "w");
    assert(f != NULL);
    fputs(s, f);
    fclose(f);
}

int main(void)
{
    char tmpl[] = "/tmp/tam-look-test-XXXXXX";
    char *dir = mkdtemp(tmpl);
    assert(dir != NULL);

    char cmd[2048];
    snprintf(cmd, sizeof(cmd), "mkdir -p '%s/sys/class/dmi/id'", dir);
    assert(system(cmd) == 0);

    char p[512];
    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/product_name", dir);
    write_str(p, "Fixture Product\n");
    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/board_name", dir);
    write_str(p, "Fixture Board\n");
    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/board_serial", dir);
    write_str(p, "SECRET-SERIAL-123\n");

    char cpu_path[512];
    snprintf(cpu_path, sizeof(cpu_path), "%s/cpu.txt", dir);
    write_str(cpu_path,
              "vendor=AuthenticAMD\n"
              "brand=Fixture Ryzen Test CPU\n"
              "codename=Zen\n"
              "family=25\n"
              "model=80\n"
              "stepping=0\n"
              "cores=8\n"
              "logical_cpus=16\n"
              "l1d_kb=32\n"
              "l1i_kb=32\n"
              "l2_kb=512\n"
              "l3_kb=8192\n"
              "features=sse4_2,avx2,aes,fma3,bmi2\n");

    setenv("TAM_HARDWARE_SYSFS_ROOT", dir, 1);
    setenv("TAM_HARDWARE_FIXTURE_CPU", cpu_path, 1);

    struct tam_hardware_report r;
    assert(tam_hardware_probe(&r) == 0);
    assert(strcmp(r.brand, "Fixture Ryzen Test CPU") == 0);
    assert(r.cores == 8);
    assert(r.logical_cpus == 16);
    assert(r.feature_count == 5);
    assert(strcmp(r.features[0], "aes") == 0);
    assert(strcmp(r.product_name, "Fixture Product") == 0);
    assert(strcmp(r.board_name, "Fixture Board") == 0);
    assert(r.l3_kb == 8192);

    /* JSON must not leak serial */
    char jpath[] = "/tmp/tam-look-json-XXXXXX";
    int fd = mkstemp(jpath);
    assert(fd >= 0);
    FILE *f = fdopen(fd, "w+");
    assert(f != NULL);
    assert(tam_hardware_format_json(f, &r) == 0);
    rewind(f);
    char buf[8192];
    size_t n = fread(buf, 1, sizeof(buf) - 1, f);
    buf[n] = '\0';
    fclose(f);
    unlink(jpath);

    assert(strstr(buf, "\"schema\":1") != NULL);
    assert(strstr(buf, "SECRET") == NULL);
    assert(strstr(buf, "board_serial") == NULL);

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", dir);
    assert(system(cmd) == 0);

    /* Fixture 2: MacBookPro11,3 dual-GPU + BCM4360 + nouveau atomic=0 + applesmc + hid_apple */
    char tmpl2[] = "/tmp/tam-look-mac11-XXXXXX";
    char *mac = mkdtemp(tmpl2);
    assert(mac != NULL);
    snprintf(cmd, sizeof(cmd),
             "mkdir -p '%s/sys/class/dmi/id' '%s/sys/block/sda' '%s/sys/class/net/lo' "
             "'%s/sys/class/drm/card0' '%s/sys/class/drm/card0-eDP-1' "
             "'%s/sys/class/drm/card1' '%s/sys/class/drm/card1-eDP-2' "
             "'%s/sys/module/nouveau/parameters' '%s/sys/module/hid_apple/parameters' "
             "'%s/sys/class/hwmon/hwmon1' '%s/sys/class/leds/smc::kbd_backlight' "
             "'%s/sys/class/backlight/gmux_backlight' "
             "'%s/sys/bus/pci/devices/0000:03:00.0' '%s/proc'",
             mac, mac, mac, mac, mac, mac, mac, mac, mac, mac, mac, mac, mac, mac);
    assert(system(cmd) == 0);

    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/sys_vendor", mac);
    write_str(p, "Apple Inc.\n");
    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/product_name", mac);
    write_str(p, "MacBookPro11,3\n");
    snprintf(p, sizeof(p), "%s/sys/block/sda/removable", mac);
    write_str(p, "0\n");
    snprintf(p, sizeof(p), "%s/sys/class/drm/card0/driver", mac);
    write_str(p, "nouveau\n");
    snprintf(p, sizeof(p), "%s/sys/class/drm/card0-eDP-1/status", mac);
    write_str(p, "connected\n");
    snprintf(p, sizeof(p), "%s/sys/class/drm/card1/driver", mac);
    write_str(p, "i915\n");
    snprintf(p, sizeof(p), "%s/sys/class/drm/card1-eDP-2/status", mac);
    write_str(p, "disconnected\n");
    snprintf(p, sizeof(p), "%s/sys/module/nouveau/parameters/atomic", mac);
    write_str(p, "0\n");
    snprintf(p, sizeof(p), "%s/sys/module/hid_apple/parameters/fnmode", mac);
    write_str(p, "2\n");
    snprintf(p, sizeof(p), "%s/sys/class/hwmon/hwmon1/name", mac);
    write_str(p, "applesmc\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:03:00.0/vendor", mac);
    write_str(p, "0x14e4\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:03:00.0/device", mac);
    write_str(p, "0x43a0\n");
    snprintf(p, sizeof(p), "%s/proc/meminfo", mac);
    write_str(p, "MemTotal:       16384000 kB\nSwapTotal:             0 kB\n");

    setenv("TAM_HARDWARE_SYSFS_ROOT", mac, 1);
    struct tam_hardware_report mr;
    assert(tam_hardware_probe(&mr) == 0);
    assert(mr.is_apple == 1);
    assert(mr.has_applesmc == 1);
    assert(mr.has_mbpfan == 0);
    assert(mr.has_hid_apple == 1);
    assert(mr.hid_apple_fnmode == 2);
    assert(mr.has_kbd_backlight == 1);
    assert(strcmp(mr.display_backlight, "gmux_backlight") == 0);
    assert(mr.has_bcm4360 == 1);
    assert(mr.net_count == 0);
    assert(mr.gpu_count == 2);
    assert(strcmp(mr.gpus[0].card, "card0") == 0 && mr.gpus[0].connected == 1);
    assert(strcmp(mr.gpus[1].card, "card1") == 0 && mr.gpus[1].connected == 0);
    assert(mr.has_nouveau == 1 && mr.nouveau_atomic == 0);

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", mac);
    assert(system(cmd) == 0);

    /* Fixture 3: MacBook5,1 (macpeggy) 2 GiB RAM, USB-only, BCM4322, forcedeth, GeForce 9400M */
    char tmpl3[] = "/tmp/tam-look-mac51-XXXXXX";
    char *m51 = mkdtemp(tmpl3);
    assert(m51 != NULL);
    snprintf(cmd, sizeof(cmd),
             "mkdir -p '%s/sys/class/dmi/id' '%s/sys/block/sdb' '%s/sys/class/net/enp0s10' "
             "'%s/sys/bus/pci/devices/0000:02:00.0' '%s/sys/bus/pci/devices/0000:03:00.0' '%s/proc'",
             m51, m51, m51, m51, m51, m51);
    assert(system(cmd) == 0);

    snprintf(p, sizeof(p), "%s/sys/class/dmi/id/product_name", m51);
    write_str(p, "MacBook5,1\n");
    snprintf(p, sizeof(p), "%s/sys/block/sdb/removable", m51);
    write_str(p, "1\n");
    snprintf(p, sizeof(p), "%s/sys/class/net/enp0s10/driver", m51);
    write_str(p, "forcedeth\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:02:00.0/vendor", m51);
    write_str(p, "0x10de\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:02:00.0/device", m51);
    write_str(p, "0x0863\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:03:00.0/vendor", m51);
    write_str(p, "0x14e4\n");
    snprintf(p, sizeof(p), "%s/sys/bus/pci/devices/0000:03:00.0/device", m51);
    write_str(p, "0x432b\n");
    snprintf(p, sizeof(p), "%s/proc/meminfo", m51);
    write_str(p, "MemTotal:        2048000 kB\nSwapTotal:             0 kB\n");

    setenv("TAM_HARDWARE_SYSFS_ROOT", m51, 1);
    struct tam_hardware_report m51r;
    assert(tam_hardware_probe(&m51r) == 0);
    assert(m51r.is_apple == 1);
    assert(m51r.storage_internal_count == 0 && m51r.storage_removable_count == 1);
    assert(m51r.has_forcedeth == 1);
    assert(m51r.has_nv50_9400m == 1);
    assert(m51r.has_bcm4322 == 1);
    assert(m51r.mem_total_mib == 2000 && m51r.swap_total_mib == 0);

    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", m51);
    assert(system(cmd) == 0);

    /* Fixture 4: B9 — nouveau with unreadable /sys/module/nouveau/parameters/atomic (0400/0000) */
    char tmpl4[] = "/tmp/tam-look-b9-XXXXXX";
    char *b9 = mkdtemp(tmpl4);
    assert(b9 != NULL);
    snprintf(cmd, sizeof(cmd),
             "mkdir -p '%s/sys/class/drm/card0' '%s/sys/module/nouveau/parameters' "
             "'%s/proc' '%s/usr/lib/modprobe.d' '%s/etc/modprobe.d'",
             b9, b9, b9, b9, b9);
    assert(system(cmd) == 0);

    snprintf(p, sizeof(p), "%s/sys/class/drm/card0/driver", b9);
    write_str(p, "nouveau\n");
    char apath[512];
    snprintf(apath, sizeof(apath), "%s/sys/module/nouveau/parameters/atomic", b9);
    write_str(apath, "0\n");
    assert(chmod(apath, 0000) == 0);

    if (geteuid() != 0) {
        /* Case 4a: unreadable sysfs, no cmdline, no modprobe.d */
        setenv("TAM_HARDWARE_SYSFS_ROOT", b9, 1);
        struct tam_hardware_report b9r;
        assert(tam_hardware_probe(&b9r) == 0);
        assert(b9r.has_nouveau == 1);
        assert(b9r.nouveau_atomic == -1);
        assert(b9r.nouveau_atomic_unreadable == 1);
        assert(b9r.nouveau_atomic_requested == -1);
        assert(b9r.nouveau_atomic_source[0] == '\0');

        /* Case 4b: unreadable sysfs + /usr/lib/modprobe.d requests atomic=1 */
        snprintf(p, sizeof(p), "%s/usr/lib/modprobe.d/50-tamlinux-nouveau.conf", b9);
        write_str(p, "# Tamlinux default\noptions nouveau atomic=1\n");
        assert(tam_hardware_probe(&b9r) == 0);
        assert(b9r.has_nouveau == 1);
        assert(b9r.nouveau_atomic == -1);
        assert(b9r.nouveau_atomic_requested == 1);
        assert(strcmp(b9r.nouveau_atomic_source, "modprobe.d") == 0);

        /* Case 4c: /etc/modprobe.d overrides same basename to atomic=0 */
        snprintf(p, sizeof(p), "%s/etc/modprobe.d/50-tamlinux-nouveau.conf", b9);
        write_str(p, "options nouveau modeset=1 atomic=0\n");
        assert(tam_hardware_probe(&b9r) == 0);
        assert(b9r.nouveau_atomic == -1);
        assert(b9r.nouveau_atomic_requested == 0);
        assert(strcmp(b9r.nouveau_atomic_source, "modprobe.d") == 0);

        /* Case 4d: /proc/cmdline nouveau.atomic=1 overrides modprobe.d */
        snprintf(p, sizeof(p), "%s/proc/cmdline", b9);
        write_str(p, "BOOT_IMAGE=/vmlinuz-linux nouveau.atomic=0 quiet nouveau.atomic=1\n");
        assert(tam_hardware_probe(&b9r) == 0);
        assert(b9r.nouveau_atomic == -1);
        assert(b9r.nouveau_atomic_requested == 1);
        assert(strcmp(b9r.nouveau_atomic_source, "cmdline") == 0);
    }

    assert(chmod(apath, 0600) == 0);
    snprintf(cmd, sizeof(cmd), "rm -rf '%s'", b9);
    assert(system(cmd) == 0);
    puts("test_look: all tests passed");
    return 0;
}
