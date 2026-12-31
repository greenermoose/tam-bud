#include <tam.h>
#include <tam_uni.h>

#include "install.h"
#include "look.h"
#include "upgrade.h"
#include "version.h"
#include "where.h"

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

static void print_grow_main_help(void)
{
    fputs(
        "tam-grow - install, update and inspect Tamlinux\n\n"
        "Usage: tam-grow <subcommand> [arguments] [options]\n\n"
        "Subcommands:\n"
        "  grow [--cultivar NAME|VER] [SUBCMD]   install or manage a Tamlinux scion\n"
        "  install [SUBCMD]                      alias forwarding to grow\n"
        "  chop [OPTIONS]                        stump-cut back to a bare rootstock\n"
        "  rollback [--apply] [--digest HASH]    roll back to the previous cultivar\n"
        "  uninstall [--self] [--root DIR]       remove the scion (or tam-bud)\n"
        "  upgrade [--check|--apply]             discover, build and switch source stages\n"
        "  switch STAGE [OPTIONS]                switch pinned tam source generations\n"
        "  look [--json|--check [ID]|--terse]    display host and hardware information\n"
        "  inspect [--json|--check [ID]|--terse] alias for look\n"
        "  check [ID] [--json|--terse]           evaluate workstation health findings\n"
        "  where PATH                            show cultivar or package ownership\n\n"
        "Options:\n"
        "  --help, -h                            show this help\n"
        "  --version, -v, -V                     show version\n",
        stdout);
}

int main(int argc, char **argv)
{
    if (argc <= 1 || strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0 ||
        strcmp(argv[1], "help") == 0) {
        print_grow_main_help();
        return 0;
    }

    const char *arg = argv[1];

    if (strcmp(arg, "--version") == 0 || strcmp(arg, "-v") == 0 || strcmp(arg, "-V") == 0) {
        if (argc > 2) {
            fputs("tam-grow: too many arguments\n", stderr);
            return 2;
        }
        printf("tam-grow %s\n", TAM_COMMAND_VERSION);
        return 0;
    }

    /* Grow finishes or undoes an interrupted update, so it must still run.
     * It checks for one itself before it installs or removes anything. */
    bool recovery = strcmp(arg, "grow") == 0 || strcmp(arg, "rollback") == 0;
    if (!recovery) {
        int guard = tam_install_guard("tam-grow");
        if (guard > 0)
            fputs("To finish it, run as root: tam grow resume --apply\n"
                  "To undo it, run as root: tam grow rollback --apply\n", stderr);
        if (guard != 0)
            return 1;
    }

    (void)tam_locale_init();

    if (strcmp(arg, "grow") == 0) return tam_cmd_grow(argc - 2, argv + 2);
    if (strcmp(arg, "install") == 0) return cmd_install(argc - 2, argv + 2);
    if (strcmp(arg, "chop") == 0) return tam_cmd_chop(argc - 2, argv + 2);
    if (strcmp(arg, "rollback") == 0) return tam_cmd_rollback(argc - 2, argv + 2);
    if (strcmp(arg, "uninstall") == 0) return tam_cmd_uninstall(argc - 2, argv + 2);
    if (strcmp(arg, "upgrade") == 0) return tam_cmd_upgrade(argc - 2, argv + 2);
    if (strcmp(arg, "switch") == 0) return tam_cmd_switch(argc - 2, argv + 2);
    if (strcmp(arg, "look") == 0) return cmd_look(argc - 2, argv + 2);
    if (strcmp(arg, "inspect") == 0) return cmd_inspect(argc - 2, argv + 2);
    if (strcmp(arg, "check") == 0) return cmd_check(argc - 2, argv + 2);
    if (strcmp(arg, "where") == 0) return cmd_where(argc - 2, argv + 2);

    fprintf(stderr, "tam-grow: unrecognized subcommand '%s'\n", arg);
    fputs("Run 'tam-grow --help' for available subcommands.\n", stderr);
    return 2;
}
