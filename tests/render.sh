#!/bin/sh
# Compatibility for the documented UPDATE=1 invocation.
exec "${LUAJIT:-luajit}" "$(dirname "$0")/render.lua" "$@"
