#!/bin/sh
# This launcher stays with the image's Grow tools across scion updates.
PATH=/usr/sbin:/usr/bin:/sbin:/bin
export PATH
unset TAM_PROBE_ROOT
exec /bin/sh /opt/tam-bud/grow/start.sh update "$@"
