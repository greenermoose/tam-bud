#include <tam.h>
#include <tam_uni.h>

#include "wipe.h"

#include <string.h>

int main(int argc, char **argv)
{
    (void)tam_locale_init();
    if (argc >= 2 && strcmp(argv[1], "wipe") == 0) {
        return tam_cmd_wipe(argc - 2, argv + 2);
    }
    return tam_cmd_wipe(argc - 1, argv + 1);
}
