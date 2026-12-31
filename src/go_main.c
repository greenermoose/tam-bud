#include <tam.h>
#include <tam_uni.h>

#include "run_cmd.h"
#include "start.h"
#include "version.h"

#include <stdio.h>
#include <string.h>

static void print_go_main_help(void)
{
    fputs(
        "tam-go - launch Tamlinux activities and commands\n\n"
        "Usage: tam-go [go|start] [--list|--check]\n"
        "       tam-go run COMMAND [ARGS...]\n\n"
        "Subcommands:\n"
        "  go [--list|--check]      open the searchable activity menu (default)\n"
        "  start [--list|--check]   alias for go\n"
        "  run COMMAND [ARGS...]    launch an installed Tamlinux cultivar command\n\n"
        "Options:\n"
        "  --help, -h               show this help\n"
        "  --version, -v, -V        show version\n",
        stdout);
}

int main(int argc, char **argv)
{
    if (argc >= 2 && (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0 ||
                      strcmp(argv[1], "help") == 0)) {
        print_go_main_help();
        return 0;
    }

    if (argc >= 2 && (strcmp(argv[1], "--version") == 0 || strcmp(argv[1], "-v") == 0 ||
                      strcmp(argv[1], "-V") == 0)) {
        if (argc > 2) {
            fputs("tam-go: too many arguments\n", stderr);
            return 2;
        }
        printf("tam-go %s\n", TAM_COMMAND_VERSION);
        return 0;
    }

    int guard = tam_install_guard("tam-go");
    if (guard > 0)
        fputs("To finish it, run as root: tam grow resume --apply\n"
              "To undo it, run as root: tam grow rollback --apply\n", stderr);
    if (guard != 0)
        return 1;

    (void)tam_locale_init();

    if (argc <= 1)
        return tam_cmd_start(0, NULL);

    const char *arg = argv[1];
    if (strcmp(arg, "go") == 0 || strcmp(arg, "start") == 0)
        return tam_cmd_start(argc - 2, argv + 2);
    if (strcmp(arg, "run") == 0)
        return tam_cmd_run(argc - 2, argv + 2);
    if (arg[0] == '-')
        return tam_cmd_start(argc - 1, argv + 1);

    fprintf(stderr, "tam-go: unrecognized subcommand '%s'\n", arg);
    fputs("Run 'tam-go --help' for available subcommands.\n", stderr);
    return 2;
}
