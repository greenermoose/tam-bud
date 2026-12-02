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

    char cmd[512];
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
    puts("test_look: all tests passed");
    return 0;
}
