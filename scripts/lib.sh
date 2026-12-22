# Shared by the scripts in this folder, which source it.
# shellcheck shell=bash

# Drops control characters except newline and tab, so a host can't send terminal escapes.
plain() {
    tr -d '\000-\010\013-\037\177'
}
