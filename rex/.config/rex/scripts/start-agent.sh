#!/usr/bin/env bash
# start-agent.sh - run an agent as the command of a Rex block, set up
# as the agent windows that init.lua's claude and codex actions open.
# Usage: start-agent.sh claude|codex [agent args...]

case "$1" in
    claude|codex) ;;
    *)
        printf 'Usage: %s claude|codex [agent args...]\n' "${0##*/}" >&2
        exit 64
        ;;
esac

# Rex runs a block's command in fish's login environment, which doesn't activate mise, so
# mise's shims go first on PATH: they pick each project's version from the directory a
# command runs in.
PATH=${MISE_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/mise}/shims:$PATH
export PATH

# Codex's shared background server keeps the environment of the terminal that started it,
# so its commands and hooks would see that terminal's REX_BLOCK and PATH, not this window's.
if [[ $1 == codex ]]; then
    set -- codex --no-daemon "${@:2}"
fi

# Job control runs the agent in its own process group, which bash makes the terminal's
# foreground one, so Rex sees the agent, not this script, as the program running in the
# window and names the tab after it or the title it sets.
set -m
"$@"
exit_status=$?
set +m

# Keep the window a few seconds, long enough to read what the agent prints at the end. A key
# press keeps it open until Ctrl+C.
timeout=5
printf '\n[%s exited with status %d]\n' "$1" "$exit_status"
printf 'Press any key within %ss to keep this window open;\notherwise it will close automatically...' "$timeout"

if IFS= read -r -s -n 1 -t "$timeout" _; then
    printf '\nKept open. Press Ctrl+C to close this window.\n'
    trap 'printf "\n"; exit "$exit_status"' INT TERM

    while :; do
        sleep 86400 &
        wait "$!"
    done
fi

exit "$exit_status"
