#!/bin/sh
# Compatibility for the documented UPDATE=1 invocation.
exec "${LUA:-lua}" "$(dirname "$0")/render.lua" "$@"
