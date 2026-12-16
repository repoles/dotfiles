#!/bin/sh
# start-remote-claude.sh - open Claude Code with remote control in a new tab of a Rex session.
# Usage: start-remote-claude.sh <session> [prompt]
#
# Meant to run without a terminal, e.g. from Hazel or over ssh: like the rat action, it creates
# a missing session in the directory zoxide finds for its name, but it never shows it. The tab
# opens like Cmd+F1's, through start-agent.sh, and the ID of its block is printed. Claude names
# its remote session after the Rex session and, given a prompt, starts on it right away.

if [ $# -lt 1 ] || [ $# -gt 2 ] || [ -z "$1" ]; then
	printf 'Usage: %s <session> [prompt]\n' "${0##*/}" >&2
	exit 64
fi
session=$1
prompt=$2

# Resolve a link to this script to find start-agent.sh next to it.
scripts=$(dirname -- "$(realpath -- "$0")") || exit

# Callers like Hazel run with a bare PATH, and the app puts its CLI on PATH only in its own
# terminals. The tab itself gets fish's login environment, as Cmd+F1's do.
PATH="$PATH:/opt/homebrew/bin:$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS"
export PATH

# A Rex session has no directory of its own, so the tab always opens in zoxide's.
dir=$(zoxide query -- "$session") || exit

# A label names a session only when it matches it exactly.
target=$session
if ! rex session inspect "$session" >/dev/null 2>&1; then
	target=$(rex new "$session" -c "$dir") || exit
fi

# --remote-control takes an optional name, so the name goes before the prompt, or the prompt
# would become the name.
set -- "$scripts/start-agent.sh" claude --permission-mode auto --remote-control "$session"
if [ -n "$prompt" ]; then
	set -- "$@" "$prompt"
fi

# --focus=false keeps the session on its current tab.
exec rex run -s "$target" -c "$dir" --focus=false -- "$@"
